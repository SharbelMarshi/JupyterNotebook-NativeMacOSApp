# Jupyter Notebook for Mac

A native macOS application for working with Jupyter notebooks, written in Swift with SwiftUI and AppKit. The interface is drawn by the app itself and not by a web page inside a window, so it behaves like any other Mac app: system menus and shortcuts, tabs, dark mode, Quick Look.

Kernels run in a Python that belongs to the app, separate from Anaconda, Homebrew and the system. Notebooks stay ordinary `.ipynb` files that open anywhere else.

![Preview1](Assets/View1.png)
## Features

- Code, Markdown and raw cells, with the usual Jupyter command and edit modes and their shortcuts
- Text, error, image and HTML output; ipywidgets, including `interact` and `Output`
- Markdown rendered natively: LaTeX math, tables, task lists, footnotes, reference links and HTML written inside Markdown cells
- Live preview in Markdown cells: formatting and formulas take their final look in the line itself while typing
- Right-to-left text. Every paragraph follows the direction of its own text, formulas stay left to right inside a Hebrew or Arabic sentence, and notebooks are saved so that they are still right to left when opened in JupyterLab, Jupyter Notebook or VS Code
- Inline code completion that reads the whole notebook: names, arguments, usual values and complete lines, also before a cell has run; documentation lookup with Shift+Tab
- Column names, dictionary keys and file names in completion, and a line with the arguments of a function while they are typed
- Errors and warnings explained in plain words, with the failing line and a one-click fix for common ones; the full traceback stays available
- Debugger with breakpoints, stepping, call stack and variables
- Find and replace, and an outline of the headings
- Library manager: install, update and remove Python libraries, and create a clean environment for a notebook from its imports
- Built-in terminal
- Export through nbconvert (HTML, PDF, Markdown, LaTeX, Python script, slides) and printing
- File browser with a list of running kernels; CSV and TSV files open as a sortable table
- Quick Look preview of notebooks in Finder
- Checkpoints and autosave

![Preview2](Assets/View2.png)
## Requirements

- macOS 13 or later
- An internet connection for the first launch and for installing libraries

Python does not have to be installed. On first launch the app downloads Python 3.13 and installs `notebook`, `ipykernel` and `ipywidgets`, and on request numpy, pandas, matplotlib, scipy and scikit-learn. Everything goes into `~/Library/JupyterNotebook`; nothing outside that folder is changed.

To use an existing Jupyter instead, for example from Anaconda, choose "The one Terminal finds" in Settings > Python.

## Libraries and environments

- Kernel > Install Package installs into the Python the open notebook runs in.
- Kernel > New Environment creates a separate Python with its own libraries and switches the notebook to it. The list is filled in from the notebook's imports.
- Kernel > Manage Libraries shows all environments and what is installed in them.

A notebook that uses one of these environments still names the standard Python 3 kernel in its file, so it opens normally in Jupyter on another computer.

The debugger needs ipykernel 6 or later.

## Installation

Download `Jupyter Notebook.dmg` from the [Releases](https://github.com/SharbelMarshi/JupyterNotebook-NativeMacOSApp/releases) page, open it and drag the app to the Applications folder.

The build is signed for local use and is not notarized. When the disk image has been downloaded or received over AirDrop, macOS blocks the first launch; allow it under System Settings > Privacy & Security > Open Anyway.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| Shift+Return | Run the cell and select the next one |
| Cmd+Return | Run the cell |
| Option+Return | Run the cell and insert a new one below |
| Tab | Accept the inline suggestion |
| Cmd+Right | Accept one word of the suggestion |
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

![Preview3](Assets/View3.png)
