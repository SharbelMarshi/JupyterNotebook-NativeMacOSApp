import Foundation

/// What the app knows about Python package names: reading what the user typed,
/// and finding the libraries a notebook needs.
public enum PythonPackages {
    /// Libraries whose name in `import` differs from their name on PyPI.
    static let pipNames: [String: String] = [
        "sklearn": "scikit-learn", "cv2": "opencv-python", "PIL": "pillow", "yaml": "pyyaml",
        "bs4": "beautifulsoup4", "skimage": "scikit-image", "dateutil": "python-dateutil",
        "dotenv": "python-dotenv", "docx": "python-docx", "pptx": "python-pptx", "fitz": "pymupdf",
        "serial": "pyserial", "usb": "pyusb", "Crypto": "pycryptodome", "OpenGL": "pyopengl",
        "mpl_toolkits": "matplotlib", "pylab": "matplotlib", "umap": "umap-learn",
        "tensorflow_datasets": "tensorflow-datasets", "tensorflow_probability": "tensorflow-probability",
        "tensorflow_hub": "tensorflow-hub", "sentence_transformers": "sentence-transformers",
        "torch_geometric": "torch-geometric", "pytorch_lightning": "pytorch-lightning",
        "Bio": "biopython", "attr": "attrs", "jwt": "pyjwt", "git": "gitpython", "zmq": "pyzmq",
        "win32api": "", "google": "",
    ]

    /// The modules that come with Python and are never installed.
    static let standardLibrary: Set<String> = Set("""
    __future__ __main__ _thread abc argparse array ast asyncio atexit base64 bdb binascii bisect builtins bz2 \
    calendar cmath cmd code codecs codeop collections colorsys compileall concurrent configparser contextlib \
    contextvars copy copyreg cProfile csv ctypes curses dataclasses datetime dbm decimal difflib dis doctest \
    email encodings ensurepip enum errno faulthandler fcntl filecmp fileinput fnmatch fractions ftplib functools \
    gc getopt getpass gettext glob graphlib grp gzip hashlib heapq hmac html http idlelib imaplib importlib \
    inspect io ipaddress itertools json keyword lib2to3 linecache locale logging lzma mailbox marshal math \
    mimetypes mmap modulefinder multiprocessing netrc numbers operator optparse os pathlib pdb pickle pickletools \
    pkgutil platform plistlib poplib posix posixpath pprint profile pstats pty pwd py_compile pyclbr pydoc queue \
    quopri random re readline reprlib resource rlcompleter runpy sched secrets select selectors shelve shlex \
    shutil signal site smtplib socket socketserver sqlite3 ssl stat statistics string stringprep struct \
    subprocess symtable sys sysconfig syslog tabnanny tarfile tempfile termios test textwrap threading time \
    timeit tkinter token tokenize tomllib trace traceback tracemalloc tty turtle turtledemo types typing \
    unicodedata unittest urllib uuid venv warnings wave weakref webbrowser wsgiref xml xmlrpc zipapp zipfile \
    zipimport zlib zoneinfo IPython ipykernel ipywidgets
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

    /// The name to give pip for a module, or nil when there is nothing to install.
    public static func pipName(forModule module: String) -> String? {
        let top = module.split(separator: ".").first.map(String.init) ?? ""
        guard !top.isEmpty, !standardLibrary.contains(top) else { return nil }
        if let known = pipNames[top] { return known.isEmpty ? nil : known }
        return top
    }

    /// Reads a list of packages the way people write it: separated by spaces,
    /// commas or lines, perhaps with `pip install` in front.
    public static func parse(_ text: String) -> [String] {
        var result: [String] = []
        for line in text.split(whereSeparator: { $0.isNewline }) {
            var words = splitWords(String(line))
            if let pip = words.firstIndex(where: { ["pip", "pip3", "!pip", "%pip", "!pip3"].contains($0) }),
               pip + 1 < words.count, words[pip + 1] == "install" {
                words.removeFirst(pip + 2)
            }
            for word in words {
                let name = pipNames[word].flatMap { $0.isEmpty ? nil : $0 } ?? word
                if !result.contains(name) { result.append(name) }
            }
        }
        return result
    }

    /// `numpy>=1,<3` and `package[a,b]` are one word; `numpy,pandas` is two.
    private static func splitWords(_ line: String) -> [String] {
        var words: [String] = []
        var word = ""
        var depth = 0
        let characters = Array(line)
        for (i, c) in characters.enumerated() {
            if c == "[" { depth += 1 }
            if c == "]" { depth = max(0, depth - 1) }
            var breaks = c.isWhitespace || c == ";"
            if c == ",", depth == 0 {
                let next = i + 1 < characters.count ? characters[i + 1] : " "
                breaks = !"<>=!~".contains(next)
            }
            if breaks {
                if !word.isEmpty { words.append(word) }
                word = ""
            } else if c != "\"" && c != "'" {
                word.append(c)
            }
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    /// The packages the code cells of a notebook import, by their pip names.
    /// `local` holds the names of Python files next to the notebook.
    public static func required(by sources: [String], local: Set<String> = []) -> [String] {
        var result: [String] = []
        for source in sources where !source.hasPrefix("%%") {
            for raw in source.split(whereSeparator: { $0.isNewline }) {
                for statement in raw.split(separator: ";") {
                    let text = statement.trimmingCharacters(in: .whitespaces)
                    var modules: [String] = []
                    if text.hasPrefix("import ") {
                        let list = text.dropFirst(7).split(separator: "#").first ?? ""
                        modules = list.split(separator: ",").compactMap {
                            $0.split(separator: " ").first.map(String.init)
                        }
                    } else if text.hasPrefix("from "), text.contains(" import ") {
                        modules = [text.dropFirst(5).split(separator: " ").first.map(String.init) ?? ""]
                    }
                    for module in modules {
                        guard let top = module.split(separator: ".", omittingEmptySubsequences: false).first.map(String.init),
                              !top.isEmpty, top.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
                              !local.contains(top), let name = pipName(forModule: top),
                              !result.contains(name) else { continue }
                        result.append(name)
                    }
                }
            }
        }
        return result
    }

    /// The module named by `No module named 'x.y'`.
    public static func missingModule(in message: String) -> String? {
        guard let start = message.range(of: "No module named '"),
              let end = message[start.upperBound...].firstIndex(of: "'") else { return nil }
        return pipName(forModule: String(message[start.upperBound..<end]))
    }

    /// How much of a download is done, from `Progress 262144 of 35312578`.
    /// Small files are over at once and get no fraction.
    public static func fraction(of line: String) -> Double? {
        let words = line.split(separator: " ")
        guard words.count == 4, words[0] == "Progress", words[2] == "of",
              let done = Double(words[1]), let total = Double(words[3]), total > 3_000_000 else { return nil }
        return min(1, max(0, done / total))
    }

    /// A line of pip's output in plain words, or nil when it says nothing new.
    public static func status(of line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("Downloading Python") { return "Downloading Python…" }
        if text.hasPrefix("Creating the environment") { return "Preparing the environment…" }
        if text.hasPrefix("Collecting ") { return "Finding what is needed…" }
        if text.hasPrefix("Installing collected packages") { return "Installing. This is the last step…" }
        if text.hasPrefix("Building wheel") || text.hasPrefix("Preparing metadata") { return "Preparing the libraries…" }
        if text.hasPrefix("Downloading "), !text.contains(".metadata") {
            // Downloading tensorflow-2.22.1-cp313-cp313-macosx_12_0_arm64.whl (245.5 MB)
            let words = text.split(separator: " ", maxSplits: 2).map(String.init)
            guard words.count > 1, let file = words[1].split(separator: "/").last,
                  let name = file.split(separator: "-").first else { return nil }
            let size = words.count > 2 && words[2].contains("MB") ? " " + words[2] : ""
            return "Downloading \(name.replacingOccurrences(of: "_", with: "-"))\(size)…"
        }
        return nil
    }

    /// A name for a folder and a kernel: lower case letters, digits and dashes.
    public static func slug(_ name: String) -> String {
        var result = ""
        for c in name.lowercased() {
            if c.isASCII, c.isLetter || c.isNumber { result.append(c) } else if !result.hasSuffix("-") { result.append("-") }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "environment" : String(trimmed.prefix(40))
    }
}
