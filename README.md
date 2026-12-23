# Jupyter Notebook for Mac

A native macOS application for working with Jupyter notebooks, written in Swift with SwiftUI and AppKit. The interface is drawn by the app itself and not by a web page inside a window, so it behaves like any other Mac app: system menus and shortcuts, tabs, dark mode, Quick Look.

Kernels come from a regular Jupyter server that the app starts in the background. Existing Python environments, packages and kernels are used as they are, and notebooks stay ordinary `.ipynb` files that open anywhere else.

## Features

- Code, Markdown and raw cells, with the usual Jupyter command and edit modes and their shortcuts
- Text, error, image and HTML output; ipywidgets, including `interact` and `Output`
- Markdown rendered natively: LaTeX math, tables, task lists, footnotes, reference links and HTML written inside Markdown cells
- Live preview under a Markdown cell while typing
- Right-to-left text. Every paragraph follows the direction of its own text, formulas stay left to right inside a Hebrew or Arabic sentence, and notebooks are saved so that they are still right to left when opened in JupyterLab, Jupyter Notebook or VS Code
- Code completion from the kernel, shown inline, and documentation lookup with Shift+Tab
- Debugger with breakpoints, stepping, call stack and variables
- Find and replace, and an outline of the headings
- Built-in terminal
- Export through nbconvert (HTML, PDF, Markdown, LaTeX, Python script, slides) and printing
- File browser with a list of running kernels; CSV and TSV files open as a sortable table
- Quick Look preview of notebooks in Finder
- Checkpoints and autosave

## Requirements

- macOS 13 or later
- Python 3

If Jupyter is already installed (through pip or Anaconda), the app uses it. It starts `jupyter server` from the login shell, which means it finds the same Python that Terminal does. A different installation can be selected in Settings > Jupyter by giving the full path, for example `/opt/homebrew/bin/jupyter`.

If no Jupyter installation is found, the app offers to set one up on first launch. This creates a virtual environment in `~/Library/JupyterNotebook` and installs `notebook`, `ipykernel` and `ipywidgets` into it. Nothing outside that folder is changed. Further packages can be added from a cell with `%pip install`.

The debugger needs ipykernel 6 or later.

## Installation

Download `Jupyter Notebook.dmg` from the [Releases](https://github.com/SharbelMarshi/JupyterNotebook-NativeMacOSApp/releases) page, open it and drag the app to the Applications folder.

The build is signed for local use and is not notarized. When the disk image has been downloaded or received over AirDrop, macOS blocks the first launch; allow it under System Settings > Privacy & Security > Open Anyway.

## Source code

This repository holds the Swift source of the app. The Xcode project file is not included; builds are published as a disk image on the Releases page. The app depends on two Swift packages, [SwiftMath](https://github.com/mgriebling/SwiftMath) and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| Shift+Return | Run the cell and select the next one |
| Cmd+Return | Run the cell |
| Option+Return | Run the cell and insert a new one below |
| Tab | Accept the inline suggestion |
| Option+] / Option+[ | Next / previous suggestion |
| Shift+Tab | Show documentation for the name at the cursor |
| Cmd+\ | Toggle a breakpoint on the current line |
| Cmd+/ | Comment or uncomment the line |
| Esc | Command mode (A, B, M, Y, D D and the other Jupyter keys) |

## Notes and limitations

- ipywidgets are web components, so each widget is shown in a small web view connected to the kernel. The widget code is bundled with the app. Third-party widget libraries such as ipympl or bqplot are loaded from jsDelivr the first time they are used and need a network connection.
- A widget works only while its kernel is running. After reopening a notebook, run the cell again.
- HTML and JavaScript outputs (pandas tables, Plotly figures) are also shown in a web view.
- JupyterLab extensions are not supported. They are plug-ins for the JupyterLab web front end, which this app does not contain. Jupyter server extensions and additional kernels work as usual.

## Project structure

| Folder | Contents |
| --- | --- |
| `Sources/Core` | Notebook file format, Markdown and HTML parsing, text direction, kernel messages. No UI code. |
| `Sources/Markdown` | Markdown and math rendering |
| `Sources/Notebook` | Notebook document, cell editor, output views |
| `Sources/Server` | Starting Jupyter and talking to kernels |
| `Sources/Browser` | File browser |
| `Sources/Tools` | Debugger, terminal, export, find and outline, CSV viewer |
| `QuickLook` | Finder preview extension |
| `Resources` | App icon, assets and the bundled widget code |
