const { parentPort, workerData } = require('node:worker_threads')
const dispatch = require('./orca-breathe.node')

function run(request) {
  const reply = JSON.parse(dispatch(JSON.stringify(request)))
  if (reply.error) {
    throw new Error(reply.error)
  }
  return reply.result
}

run({ op: 'open', root: workerData.root })
parentPort.on('message', ({ id, params }) => {
  if (params === null) {
    run({ op: 'close' })
    parentPort.close()
    return
  }
  try {
    const result = run({ op: 'call', params })
    if (result.isError) {
      throw new Error('Tool refused')
    }
    const value = result.structuredContent ?? JSON.parse(result.content[0].text)
    parentPort.postMessage({ id, value })
  } catch {
    parentPort.postMessage({ id, value: null })
  }
})
