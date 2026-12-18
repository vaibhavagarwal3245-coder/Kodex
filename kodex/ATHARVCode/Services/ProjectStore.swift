import Foundation
import SwiftUI

@MainActor
final class ProjectStore: ObservableObject {
    @Published var projectURL: URL
    @Published var files: [ProjectFile] = []
    @Published var openFiles: [URL] = []
    @Published var selectedFile: URL?
    @Published var fileContents: [String: String] = [:]
    @Published var status = "Ready"

    private let fileManager = FileManager.default
    private var pendingSaves: [String: DispatchWorkItem] = [:]

    init() {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let projectsDirectory = documents.appendingPathComponent("ATHARVProjects", isDirectory: true)
        let starterDirectory = projectsDirectory.appendingPathComponent("MyFirstProject", isDirectory: true)
        projectURL = starterDirectory

        do {
            try fileManager.createDirectory(at: starterDirectory, withIntermediateDirectories: true)
            createStarterFilesIfNeeded(in: starterDirectory)
        } catch {
            status = "Workspace setup failed: \(error.localizedDescription)"
        }

        refreshFiles()
        if let firstFile = files.first(where: { !$0.isDirectory }) {
            open(firstFile.url)
        }
    }

    private func createStarterFilesIfNeeded(in folder: URL) {
        let starterFiles: [(String, String)] = [
            ("index.html", """
            <!doctype html>
            <html>
            <head>
              <meta name="viewport" content="width=device-width, initial-scale=1">
              <link rel="stylesheet" href="styles.css">
              <title>My first page</title>
            </head>
            <body>
              <main>
                <h1>Hello, Kodex!</h1>
                <p>Edit index.html and styles.css, then open Preview.</p>
              </main>
            </body>
            </html>
            """),
            ("styles.css", """
            body { font-family: -apple-system, sans-serif; background: #111827; color: white; }
            main { max-width: 680px; margin: 15vh auto; padding: 2rem; }
            h1 { color: #60a5fa; }
            """),
            ("main.py", "# Python source file\nprint(\"Hello from Kodex!\")\n"),
            ("main.c", """
            #include <stdio.h>

            int main(void) {
                printf("Hello from C!\\n");
                return 0;
            }
            """),
            ("main.cpp", """
            #include <iostream>
            #include <string>

            int main() {
                std::string name = "Kodex";
                std::cout << "Hello from " << name << "!\n";
                return 0;
            }
            """),
            ("Main.java", """
            public class Main {
                public static void main(String[] args) {
                    System.out.println("Hello from Kodex!");
                }
            }
            """),
            ("sample.sql", """
            -- This script runs offline using the built-in SQLite engine.
            CREATE TABLE IF NOT EXISTS tasks (
                id INTEGER PRIMARY KEY,
                title TEXT NOT NULL,
                completed INTEGER NOT NULL DEFAULT 0
            );

            DELETE FROM tasks;

            INSERT INTO tasks (title, completed)
            VALUES ('Explore Kodex', 1), ('Build my first app', 0);

            SELECT id, title, completed FROM tasks ORDER BY id;
            """),
            ("README.md", "# My First Project\n\nCreated with Kodex.\n\nRun sample.sql with the Run SQL button to try the offline SQLite database.\n")
        ]

        for (name, contents) in starterFiles {
            let url = folder.appendingPathComponent(name)
            guard !fileManager.fileExists(atPath: url.path) else { continue }
            do {
                try contents.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                status = "Could not create \(name): \(error.localizedDescription)"
            }
        }
    }

    func refreshFiles() {
        let resourceKeys: [URLResourceKey] = [.isDirectoryKey]
        let urls = (try? fileManager.contentsOfDirectory(
            at: projectURL,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles]
        )) ?? []

        files = urls.map { ProjectFile(url: $0) }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func open(_ url: URL) {
        guard !ProjectFile(url: url).isDirectory else { return }
        let key = url.path
        if fileContents[key] == nil {
            do {
                fileContents[key] = try String(contentsOf: url, encoding: .utf8)
            } catch {
                fileContents[key] = ""
                status = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        if !openFiles.contains(url) { openFiles.append(url) }
        selectedFile = url
        status = "Opened \(url.lastPathComponent)"
    }

    func content(for url: URL) -> String {
        fileContents[url.path] ?? ""
    }

    func update(_ text: String, for url: URL) {
        let key = url.path
        fileContents[key] = text
        pendingSaves[key]?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.writeFile(at: url, contents: text, updateStatus: false)
            self.pendingSaves[key] = nil
        }
        pendingSaves[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func save(_ url: URL) {
        pendingSaves[url.path]?.cancel()
        pendingSaves[url.path] = nil
        writeFile(at: url, contents: fileContents[url.path] ?? "", updateStatus: true)
    }

    private func writeFile(at url: URL, contents: String, updateStatus: Bool) {
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            if updateStatus { status = "Saved \(url.lastPathComponent)" }
        } catch {
            status = "Save failed: \(error.localizedDescription)"
        }
    }

    func saveAll() {
        for url in openFiles { save(url) }
        status = "All open files saved"
    }

    /// Writes any debounced edits immediately and silently (called when the app leaves the foreground).
    func flushAllPendingSaves() {
        for url in openFiles where pendingSaves[url.path] != nil {
            pendingSaves[url.path]?.cancel()
            pendingSaves[url.path] = nil
            writeFile(at: url, contents: fileContents[url.path] ?? "", updateStatus: false)
        }
    }

    func createFile(named name: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeSingleComponent(cleanName) else {
            status = "Enter a valid file name"
            return
        }
        let url = projectURL.appendingPathComponent(cleanName)
        guard !fileManager.fileExists(atPath: url.path) else {
            status = "That file already exists"
            return
        }

        let starter = cleanName.lowercased().hasSuffix(".html")
            ? "<!doctype html>\n<html>\n<body>\n</body>\n</html>\n"
            : ""
        do {
            try starter.write(to: url, atomically: true, encoding: .utf8)
            refreshFiles()
            open(url)
        } catch {
            status = "Could not create file: \(error.localizedDescription)"
        }
    }

    func openOrCreateLanguageFile(_ language: String) {
        let fileName: String
        let starter: String
        switch language.lowercased() {
        case "python":
            fileName = "main.py"
            starter = "# Python source file\nprint(\"Hello from Kodex!\")\n"
        case "c":
            fileName = "main.c"
            starter = "#include <stdio.h>\n\nint main(void) {\n    printf(\"Hello from C!\\n\");\n    return 0;\n}\n"
        case "c++":
            fileName = "main.cpp"
            starter = "#include <iostream>\n#include <string>\n\nint main() {\n    std::string name = \"Kodex\";\n    std::cout << \"Hello from \" << name << \"!\\n\";\n    return 0;\n}\n"
        case "java":
            fileName = "Main.java"
            starter = "public class Main {\n    public static void main(String[] args) {\n        System.out.println(\"Hello from Kodex!\");\n    }\n}\n"
        default:
            status = "Unknown language"
            return
        }

        let url = projectURL.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: url.path) {
            open(url)
            status = "Opened \(fileName)"
            return
        }
        do {
            try starter.write(to: url, atomically: true, encoding: .utf8)
            refreshFiles()
            open(url)
            status = "Created \(fileName) — press Run to execute it"
        } catch {
            status = "Could not create \(fileName): \(error.localizedDescription)"
        }
    }

    func createFolder(named name: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeSingleComponent(cleanName) else {
            status = "Enter a valid folder name"
            return
        }
        do {
            try fileManager.createDirectory(
                at: projectURL.appendingPathComponent(cleanName, isDirectory: true),
                withIntermediateDirectories: false
            )
            refreshFiles()
            status = "Created folder \(cleanName)"
        } catch {
            status = "Could not create folder: \(error.localizedDescription)"
        }
    }

    func rename(_ url: URL, to newName: String) {
        pendingSaves[url.path]?.cancel()
        pendingSaves[url.path] = nil
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeSingleComponent(cleanName) else {
            status = "Enter a valid name"
            return
        }
        let destination = url.deletingLastPathComponent().appendingPathComponent(cleanName)
        guard !fileManager.fileExists(atPath: destination.path) else {
            status = "An item with that name already exists"
            return
        }

        do {
            try fileManager.moveItem(at: url, to: destination)
            if let index = openFiles.firstIndex(of: url) { openFiles[index] = destination }
            if let contents = fileContents.removeValue(forKey: url.path) {
                fileContents[destination.path] = contents
            }
            if selectedFile == url { selectedFile = destination }
            refreshFiles()
            status = "Renamed to \(cleanName)"
        } catch {
            status = "Rename failed: \(error.localizedDescription)"
        }
    }

    func delete(_ url: URL) {
        pendingSaves[url.path]?.cancel()
        pendingSaves[url.path] = nil
        do {
            try fileManager.removeItem(at: url)
            openFiles.removeAll { $0 == url || $0.path.hasPrefix(url.path + "/") }
            fileContents = fileContents.filter { !$0.key.hasPrefix(url.path) }
            if selectedFile == url || selectedFile?.path.hasPrefix(url.path + "/") == true {
                selectedFile = openFiles.last
            }
            refreshFiles()
            status = "Deleted \(url.lastPathComponent)"
        } catch {
            status = "Delete failed: \(error.localizedDescription)"
        }
    }

    func closeTab(_ url: URL) {
        save(url)
        openFiles.removeAll { $0 == url }
        if selectedFile == url { selectedFile = openFiles.last }
    }

    func projectHTML() -> String {
        let htmlURL = projectURL.appendingPathComponent("index.html")
        return (try? String(contentsOf: htmlURL, encoding: .utf8))
            ?? "<html><body><h2>No index.html found</h2></body></html>"
    }

    private func isSafeSingleComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." &&
        !name.contains("/") && !name.contains("\\")
    }
}
