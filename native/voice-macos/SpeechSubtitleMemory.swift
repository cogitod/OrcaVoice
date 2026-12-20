import SwiftUI

struct CodexMemorySettings: View {
  let folder: String
  @State private var scope = ""
  @State private var enabled = false
  @State private var status = ""
  @State private var context = ""
  @State private var note = ""
  @State private var kind = "decision"
  @State private var busy = false

  private func load(save: Bool = false) {
    let project = scope
    let entry = note
    let category = kind
    busy = true
    status = save ? "Saving…" : "Loading…"
    DispatchQueue.global(qos: .userInitiated).async {
      let client = Breathe()
      var saved = false
      do {
        guard CodexProjects.scope(folder) == project else { throw Breathe.Failure.invalid }
        if save {
          _ = try client.saveCodexNote(project, kind: category, content: entry)
          saved = true
        }
        let result = try client.codexContext(project)
        DispatchQueue.main.async {
          context = result.isEmpty ? "No project memories yet." : result
          if save { note = "" }
          status = save ? "Saved to Breathe." : "Connected to Breathe."
          busy = false
        }
      } catch {
        let didSave = saved
        DispatchQueue.main.async {
          context = ""
          if didSave { note = "" }
          status = didSave ? "Saved. Refresh to see the latest context."
            : save ? "Save unconfirmed. Refresh before retrying." : "Cannot load memory. Check Breathe and refresh."
          busy = false
        }
      }
    }
  }

  var body: some View {
    Form {
      Section("Codex project memory") {
        if folder.isEmpty {
          Text("Choose a project folder in Orca Voice first.")
        } else {
          Text(folder).textSelection(.enabled)
          TextField("Breathe scope", text: $scope).disabled(enabled)
          Text("Use the same scope only for folders that should share memory. New local Codex chats can use Breathe tools. Voice sends project context to Codex and saves up to 900 characters of each answer to Breathe. Keep secrets out of replies.")
          Button(enabled ? "Disconnect this folder" : "Connect this folder") {
            do {
              try CodexProjects.set(folder, scope: enabled ? nil : scope)
              enabled.toggle()
              context = ""
              note = ""
              if enabled { load() } else { status = "Disconnected. Existing records and chats remain." }
            } catch { status = "Could not update this folder." }
          }.disabled(!enabled && !CodexProjects.valid(scope))
          if !enabled && !CodexProjects.valid(scope) {
            Text("Start with a letter or digit. Use up to 100 letters, digits, periods, underscores or hyphens.")
          }
          if !status.isEmpty { Text(status) }
        }
      }
      if enabled {
        Section("Recent context") {
          if !context.isEmpty { Text(context).textSelection(.enabled) }
          HStack {
            Button("Refresh") { load() }
            if !context.isEmpty { ShareLink("Export summary", item: context) }
          }
        }
        Section("Add a memory") {
          Picker("Type", selection: $kind) {
            Text("Decision").tag("decision")
            Text("Preference").tag("preference")
            Text("Handoff").tag("handoff")
          }
          TextField("What should Codex remember?", text: $note, axis: .vertical).lineLimit(2...5)
          Button("Save to Breathe") { load(save: true) }
            .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || note.unicodeScalars.count > 1500)
        }
      }
    }.formStyle(.grouped).disabled(busy).onAppear {
      let previous = CodexProjects.scope(folder)
      enabled = previous != nil
      scope = previous ?? URL(fileURLWithPath: folder).lastPathComponent
      if enabled { load() }
    }
  }
}
