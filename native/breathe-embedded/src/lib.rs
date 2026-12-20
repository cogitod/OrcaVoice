use anyhow::{ensure, Result};
use breathe_mcp::{
    instance::{InstanceLease, TransportIdentity},
    server::BreatheServer,
};
use rmcp::{
    model::CallToolRequestParams,
    service::{RoleClient, RunningService},
    ServiceExt,
};
use serde_json::{json, Value};
use std::{
    cell::RefCell,
    ffi::{c_char, CStr, CString},
    time::Duration,
};
use tokio::runtime::{Builder, Runtime};

// The Node worker owns one session. Drop the runtime before releasing its store lease.
struct Host {
    client: RunningService<RoleClient, ()>,
    runtime: Runtime,
    _lease: InstanceLease,
}

impl Host {
    fn open(path: &str) -> Result<Self> {
        let lease = InstanceLease::acquire(path, TransportIdentity::Local)?;
        let server = BreatheServer::open(&lease.owner().root)?;
        let runtime = Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()?;
        let client = runtime.block_on(async {
            let (rx, tx) = tokio::io::duplex(65536);
            let (server, client) = tokio::join!(server.serve(rx), ().serve(tx));
            let server = server?;
            tokio::spawn(server.waiting());
            Ok::<_, anyhow::Error>(client?)
        })?;
        Ok(Self {
            client,
            runtime,
            _lease: lease,
        })
    }

    fn call(&self, request: Value) -> Result<Value> {
        let params: CallToolRequestParams = serde_json::from_value(request)?;
        self.runtime.block_on(async {
            let response =
                tokio::time::timeout(Duration::from_secs(7), self.client.call_tool(params))
                    .await??;
            Ok(serde_json::to_value(response)?)
        })
    }
}

thread_local! { static HOST: RefCell<Option<Host>> = const { RefCell::new(None) }; }

fn dispatch(mut input: Value) -> Result<Value> {
    HOST.with(|cell| {
        let mut slot = cell.borrow_mut();
        match input["op"].as_str() {
            Some("open") => {
                ensure!(slot.is_none(), "already started");
                let path = input["root"]
                    .as_str()
                    .ok_or_else(|| anyhow::anyhow!("missing root"))?;
                ensure!(
                    std::path::Path::new(path).is_absolute(),
                    "absolute path required"
                );
                *slot = Some(Host::open(path)?);
            }
            Some("call") => {
                return slot
                    .as_ref()
                    .ok_or_else(|| anyhow::anyhow!("stopped"))?
                    .call(input["params"].take())
            }
            Some("close") => {
                if let Some(host) = slot.take() {
                    let _ = host.runtime.block_on(host.client.cancel());
                }
            }
            _ => anyhow::bail!("unknown operation"),
        }
        Ok(Value::Null)
    })
}

/// # Safety
/// Input must be a NUL-terminated string owned by the caller.
#[no_mangle]
pub unsafe extern "C" fn orca_dispatch(input: *const c_char) -> *mut c_char {
    let reply = std::panic::catch_unwind(|| {
        let request = serde_json::from_slice(CStr::from_ptr(input).to_bytes())?;
        dispatch(request)
    });
    let message = match reply {
        Ok(Ok(value)) => json!({"result":value}),
        Ok(Err(error)) => json!({"error":error.to_string()}),
        Err(_) => json!({"error":"native memory operation interrupted"}),
    };
    CString::new(message.to_string()).unwrap().into_raw()
}

/// # Safety
/// Release each orca_dispatch result exactly once.
#[no_mangle]
pub unsafe extern "C" fn orca_release(result: *mut c_char) {
    drop(CString::from_raw(result));
}
