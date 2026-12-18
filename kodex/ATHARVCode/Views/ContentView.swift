import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var console: ConsoleModel
    @EnvironmentObject private var execution: ExecutionService
    @AppStorage("atharv.optimization") private var optimization = "-O1"
    @State private var showNewFile = false
    @State private var showNewFolder = false
    @State private var showRename = false
    @State private var renameTarget: URL?
    @State private var nameInput = ""
    @State private var showPreview = false
    @State private var showAbout = false
    @State private var showSettings = false
    @State private var searchText = ""
    @State private var showSearch = false
    @State private var terminalVisible = true
    @State private var inputLine = ""
    @State private var showWheelImporter = false
    @State private var packages: [PythonPackage] = []
    @State private var packageMessage = ""
    /// Controls the left file explorer. When detail-only, editor+terminal use a side-by-side layout.
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    /// Neon orange accent (replaces the previous cyan/blue theme).
    private static let accent = Color(red: 1.0, green: 0.48, blue: 0.05)
    private static let bgMain = Color(red: 0.12, green: 0.11, blue: 0.10)
    private static let bgPanel = Color(red: 0.14, green: 0.13, blue: 0.12)
    private static let bgBar = Color(red: 0.15, green: 0.13, blue: 0.12)

    private var selectedName: String { store.selectedFile?.lastPathComponent ?? "No file open" }
    private var sidebarHidden: Bool { columnVisibility == .detailOnly }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 330)
        } detail: {
            VStack(spacing: 0) {
                topBar
                if showPreview {
                    HTMLPreview(projectURL: store.projectURL)
                        .overlay(alignment: .topLeading) {
                            Text("LIVE HTML PREVIEW").font(.caption2.bold()).padding(8)
                                .background(.black.opacity(0.65)).clipShape(RoundedRectangle(cornerRadius: 6)).padding(12)
                        }
                } else if sidebarHidden && terminalVisible {
                    // Expanded writing area: editor 60% | terminal 40% on the right
                    GeometryReader { geo in
                        HStack(spacing: 0) {
                            editorArea
                                .frame(width: geo.size.width * 0.60)
                            Rectangle()
                                .fill(Self.accent.opacity(0.45))
                                .frame(width: 1)
                            sideTerminalPanel
                                .frame(width: geo.size.width * 0.40)
                        }
                    }
                } else {
                    editorArea
                    if terminalVisible { terminalPanel }
                }
                statusBar
            }
            .background(Self.bgMain)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAbout = true } label: { Image(systemName: "info.circle") }
                }
            }
        }
        .tint(Self.accent)
        .preferredColorScheme(.dark)
        .alert("New file", isPresented: $showNewFile) {
            TextField("example.swift", text: $nameInput)
            Button("Create") { store.createFile(named: nameInput); nameInput = "" }
            Button("Cancel", role: .cancel) { nameInput = "" }
        } message: { Text("Create a file in the current project root.") }
        .alert("New folder", isPresented: $showNewFolder) {
            TextField("Folder name", text: $nameInput)
            Button("Create") { store.createFolder(named: nameInput); nameInput = "" }
            Button("Cancel", role: .cancel) { nameInput = "" }
        }
        .alert("Rename", isPresented: $showRename) {
            TextField("New name", text: $nameInput)
            Button("Rename") {
                if let target = renameTarget { store.rename(target, to: nameInput) }
                nameInput = ""; renameTarget = nil
            }
            Button("Cancel", role: .cancel) { nameInput = ""; renameTarget = nil }
        }
        .sheet(isPresented: $showAbout) { aboutSheet }
        .sheet(isPresented: $showSettings) { settingsSheet }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Image("KodexMark").resizable().scaledToFit().frame(width: 30, height: 30)
                Text("Kodex").font(.headline.weight(.bold))
            }.padding(.vertical, 18)
            HStack {
                Text(store.projectURL.lastPathComponent).font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button { showNewFile = true } label: { Image(systemName: "doc.badge.plus") }.help("New file")
                Button { showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }.help("New folder")
                Button { store.refreshFiles() } label: { Image(systemName: "arrow.clockwise") }
            }.padding(.horizontal, 12).padding(.bottom, 10)
            Divider()
            List {
                ForEach(store.files) { file in
                    fileRow(file)
                }
            }
            .listStyle(.sidebar)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                Button { showAbout = true } label: { Label("About Kodex", systemImage: "info.circle") }
                Text("MADE BY ATHARV").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }
        .background(Self.bgPanel)
    }

    @ViewBuilder private func fileRow(_ file: ProjectFile) -> some View {
        HStack(spacing: 9) {
            Image(systemName: file.isDirectory ? "folder.fill" : icon(for: file.fileExtension))
                .foregroundStyle(file.isDirectory ? .yellow : Self.accent)
            Text(file.name).lineLimit(1)
            Spacer(minLength: 0)
            if store.selectedFile == file.url { Circle().fill(Self.accent).frame(width: 6, height: 6) }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.open(file.url) }
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                renameTarget = file.url; nameInput = file.name; showRename = true
            }
            Button("Delete", systemImage: "trash", role: .destructive) { store.delete(file.url) }
        }
    }

    private func icon(for ext: String) -> String {
        switch ext {
        case "swift": return "swift"
        case "html", "htm": return "globe"
        case "css": return "paintbrush"
        case "py": return "chevron.left.forwardslash.chevron.right"
        case "c", "h", "cpp", "cc", "hpp", "java": return "curlybraces"
        case "sql", "db": return "cylinder"
        case "md": return "text.alignleft"
        default: return "doc.text"
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(store.openFiles, id: \.path) { url in
                        HStack(spacing: 7) {
                            Button { showPreview = false; store.selectedFile = url } label: {
                                Text(url.lastPathComponent).font(.caption.weight(store.selectedFile == url ? .bold : .regular))
                                    .foregroundStyle(store.selectedFile == url ? .white : .secondary)
                            }
                            Button { store.closeTab(url) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(store.selectedFile == url ? Self.accent.opacity(0.22) : Color.white.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            Menu {
                Section("Create or open a language file") {
                    Button { store.openOrCreateLanguageFile("Python") } label: { Label("Python · .py", systemImage: "chevron.left.forwardslash.chevron.right") }
                    Button { store.openOrCreateLanguageFile("C") } label: { Label("C · .c", systemImage: "curlybraces") }
                    Button { store.openOrCreateLanguageFile("C++") } label: { Label("C++ · .cpp", systemImage: "curlybraces") }
                    Button { store.openOrCreateLanguageFile("Java") } label: { Label("Java · .java", systemImage: "cup.and.saucer") }
                }
            } label: {
                Label("Languages", systemImage: "chevron.left.forwardslash.chevron.right").labelStyle(.iconOnly)
            }.help("Create or open Python, C, C++ and Java source files")
            Button { showSearch.toggle() } label: { Image(systemName: "magnifyingglass") }.help("Search in file")
            Button { store.saveAll() } label: { Image(systemName: "square.and.arrow.down") }.help("Save all")
            if execution.isRunning {
                Button { execution.stop() } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.22), in: Capsule())
                        .foregroundStyle(.red)
                }
                .help("Stop the running program")
            } else {
                Button { runSelectedFile() } label: {
                    Label("Run", systemImage: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.22), in: Capsule())
                        .foregroundStyle(.green)
                }
                .disabled(store.selectedFile == nil)
                .help("Run the selected file; results appear in the terminal")
            }
            Button { showPreview = true } label: { Label("Preview", systemImage: "globe") }.labelStyle(.iconOnly).help("Preview local HTML project")
            Button { showPreview = false; terminalVisible.toggle() } label: { Image(systemName: "terminal") }.help("Toggle output")
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    columnVisibility = sidebarHidden ? .all : .detailOnly
                }
            } label: {
                Image(systemName: sidebarHidden ? "sidebar.left" : "sidebar.leading")
            }
            .help(sidebarHidden ? "Show file explorer" : "Hide file explorer and expand editor")
        }
        .padding(10)
        .background(Self.bgBar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var editorArea: some View {
        VStack(spacing: 0) {
            if showSearch {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find text in current file", text: $searchText)
                    if !searchText.isEmpty {
                        Text(searchMatches).font(.caption).foregroundStyle(.secondary)
                    }
                    Button { showSearch = false; searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                }.padding(9).background(.white.opacity(0.05))
            }
            if let url = store.selectedFile {
                HStack {
                    Text(url.path.replacingOccurrences(of: store.projectURL.path + "/", with: ""))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(url.pathExtension.uppercased()).font(.caption2.bold()).foregroundStyle(Self.accent)
                }.padding(.horizontal, 14).padding(.vertical, 7)
                CodeEditorView(text: Binding(
                    get: { store.content(for: url) },
                    set: { store.update($0, for: url) }
                ), fileExtension: url.pathExtension)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("No file selected").font(.headline)
                    Text("Choose a file from the project explorer or create a new one.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func runSelectedFile() {
        guard let url = store.selectedFile else { return }
        store.saveAll()
        showPreview = false
        terminalVisible = true
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "sql", "db":
            let result = SQLiteService.execute(store.content(for: url), in: store.projectURL)
            console.append("$ Run \(url.lastPathComponent)\n\(result.formattedText)\n")
        case "html", "htm":
            showPreview = true
            console.append("Opened local HTML preview for \(url.lastPathComponent).\n")
        case "java":
            console.append("RUN FAILED: Java compiler and JVM are not bundled in this build.\nYour source file is saved; no code was executed.\n")
        default:
            // Python, C and C++ run on the real embedded engines; anything else reports clearly.
            execution.run(file: url, projectURL: store.projectURL, console: console)
        }
    }

    private var searchMatches: String {
        guard let url = store.selectedFile, !searchText.isEmpty else { return "" }
        let count = store.content(for: url).components(separatedBy: searchText).count - 1
        return "\(max(0, count)) matches"
    }

    /// Terminal below the editor (fixed height range).
    private var terminalPanel: some View { terminalBody(fillHeight: false) }

    /// Terminal beside the editor when the file explorer is hidden (fills the available height).
    private var sideTerminalPanel: some View { terminalBody(fillHeight: true) }

    private func terminalBody(fillHeight: Bool) -> some View {
        VStack(spacing: 0) {
            HStack {
                Label("TERMINAL / OUTPUT", systemImage: "terminal").font(.subheadline.bold()).foregroundStyle(.secondary)
                if execution.isRunning {
                    Text("RUNNING").font(.caption2.bold()).foregroundStyle(.green)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                }
                Spacer()
                Button { console.clear(message: "Kodex • Terminal cleared\n") } label: { Image(systemName: "trash") }
            }.padding(.horizontal, 12).padding(.vertical, 7)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(console.text).font(.system(.callout, design: .monospaced))
                            .foregroundStyle(Color.green.opacity(0.95)).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("console-bottom")
                    }
                    .padding(14)
                }
                .onChange(of: console.revision) { _ in
                    proxy.scrollTo("console-bottom", anchor: .bottom)
                }
            }
            .frame(minHeight: 220, maxHeight: fillHeight ? .infinity : 280)
            if execution.isRunning { inputBar }
        }
        .background(Color.black.opacity(0.38))
        .overlay(alignment: .top) { Rectangle().fill(Self.accent.opacity(0.45)).frame(height: 1) }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Text(">").font(.system(.callout, design: .monospaced)).foregroundStyle(Self.accent)
            TextField("Program input — press Return to send", text: $inputLine)
                .font(.system(.callout, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .onSubmit { sendInputLine() }
            Button("Send") { sendInputLine() }
            Button("EOF") { execution.sendEOF() }.help("Send end-of-file (Ctrl-D)")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.white.opacity(0.06))
        .overlay(alignment: .top) { Divider() }
    }

    private func sendInputLine() {
        let line = inputLine
        inputLine = ""
        execution.sendInput(line)
    }

    private var statusBar: some View {
        HStack {
            Circle().fill(.green).frame(width: 6, height: 6)
            Text(store.status).lineLimit(1)
            Spacer()
            Text(selectedName).lineLimit(1)
            Text("UTF-8").padding(.leading, 8)
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 7)
        .background(Self.bgBar)
    }

    private var aboutSheet: some View {
        VStack(spacing: 14) {
            Image("KodexMark").resizable().scaledToFit().frame(width: 112, height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            Text("Kodex").font(.largeTitle.bold())
            Text("A native offline-first iPad coding workspace.")
            Text("MADE BY ATHARV").font(.headline).tracking(2).foregroundStyle(Self.accent)
            Text("Version 1.6 • Offline Python, C and C++ • SQLite")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Done") { showAbout = false }.buttonStyle(.borderedProminent)
        }.padding(32).presentationDetents([.medium])
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Label("Dark interface", systemImage: "moon.fill")
                    Text("The Stage 1 build uses a fixed dark theme. Additional themes are planned.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Workspace") {
                    LabeledContent("Project", value: store.projectURL.lastPathComponent)
                    LabeledContent("Storage", value: "On this iPad")
                    Button("Save all open files") { store.saveAll() }
                }
                Section("Offline engines") {
                    Label("Python 3 (embedded CPython) — runs .py files", systemImage: "chevron.left.forwardslash.chevron.right")
                    Label("C (Clang → WebAssembly → WAMR) — runs .c files", systemImage: "curlybraces")
                    Label("C++ (Clang + libc++ → WebAssembly) — runs .cpp files", systemImage: "curlybraces")
                    Text("No network, server or JIT is used. Source is saved before every run. Java has an editor only; SQL and HTML preview keep their built-in engines.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("C / C++ compiler") {
                    Picker("Optimization", selection: $optimization) {
                        Text("-O0 (fastest compile)").tag("-O0")
                        Text("-O1 (default)").tag("-O1")
                        Text("-O2 (fastest programs)").tag("-O2")
                    }
                    Text("Programs run on an interpreter, so they are slower than native apps. C++ exceptions and threads are not supported by this WebAssembly toolchain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Python packages (offline)") {
                    if packages.isEmpty {
                        Text("No extra packages installed.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(packages) { package in
                        HStack {
                            Text("\(package.name) \(package.version)")
                            Spacer()
                            Button(role: .destructive) { removePackage(package.name) } label: { Image(systemName: "trash") }
                        }
                    }
                    Button("Import wheel (.whl)…") { showWheelImporter = true }
                    if !packageMessage.isEmpty { Text(packageMessage).font(.caption) }
                    Text("Only pure-Python wheels can be imported (no native code). Dependencies must be imported one by one.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .task { await refreshPackages() }
            .fileImporter(isPresented: $showWheelImporter,
                          allowedContentTypes: [UTType(filenameExtension: "whl") ?? .data, .zip],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { importWheels(urls) }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { showSettings = false } } }
        }.presentationDetents([.medium, .large])
    }

    private func refreshPackages() async {
        let list = await PythonRuntime.shared.installedPackages()
        packages = list.map { PythonPackage(name: $0.name, version: $0.version) }
    }

    private func importWheels(_ urls: [URL]) {
        Task {
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                let temporary = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                do {
                    try FileManager.default.copyItem(at: url, to: temporary)
                } catch {
                    packageMessage = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
                    if access { url.stopAccessingSecurityScopedResource() }
                    continue
                }
                if access { url.stopAccessingSecurityScopedResource() }
                let result = await PythonRuntime.shared.installWheel(at: temporary)
                try? FileManager.default.removeItem(at: temporary)
                packageMessage = result.message
            }
            await refreshPackages()
        }
    }

    private func removePackage(_ name: String) {
        Task {
            let result = await PythonRuntime.shared.removePackage(named: name)
            packageMessage = result.message
            await refreshPackages()
        }
    }
}

struct PythonPackage: Identifiable {
    let name: String
    let version: String
    var id: String { name }
}
