# My editor

This is a text editor I wrote for my personal use. The design goals are roughly:

- Small and simple, so I can make modifications with understanding.
- Fast, unless it conflicts too much with the previous point.
- Preserve the nice parts of my Emacs experience.

![](./screenshot.png)

If you want to make this editor yours, there's two options:

1) Use a binary build and customize `editor.config`. There's a few starter templates,
   depending on where you are coming from.

2) Modify the code and compile your own build.

## Building from source

The editor is written in Jai, which is not publicly available yet, but hopefully will be soon.

Make a debug build with:

```
jai [-x64] build.jai
```

The binary releases are compiled with:

```
jai -optimized_debug build.jai - -bundle -no-sanity -no-windows-console
```

The build file contains information about more options.

Tested on Jai version `0.3.02`.

The code compiles and runs on Windows and macOS (although the macOS build isn't signed).
Linux support coming soon.

## Temporary limitations

This is an early alpha. Bugs and occasional crashes may happen. Save often.

I work mostly with files indented by spaces and line-terminated by LF. Support for tabs and CRLF may be spotty.

**Language support**

Only C/C++, Jai, GLSL, Rust and C#, are supported right now. I plan to add more languages as I need them.
If you want to add support for a language for yourself, look at the existing `lang_xyz.jai` files.

**Performance**

The parser for indentation and lexers for syntax highlighting need to get faster or incremental.
The editor turns them off for files above 10 megabytes.

**Config**

The config file option is pretty weak compared to modifying the source. Eventually, many code-only things will
be modifiable through config, for instance animation speeds, sizes and layouts, custom themes...

**Misc**

The search_in_project command requires Ripgrep to be installed on your system. Long-term, project search will not rely on external tools.

## Contributing

Small bugfixes and performance improvements are welcome, as well as lexers for new programming languages.
I would speculatively also accept a Linux build, Vulkan renderer for Windows and Linux and Metal renderer for macOS,
but if you plan to do either of these, please reach out and talk with me first.

If you want to make bigger changes, your own version of the editor would be a better place to do that.

## Acknowledgements

- Jonathan Blow, for making the Jai programming language.
- [Emacs](https://www.gnu.org/software/emacs/), for teaching me that I can live without IDEs.
- [Emacs](https://www.gnu.org/software/emacs/), for getting slower and buggier over time, making me do this.
- [Focus Editor](https://focus-editor.dev/), with which this editor shares the simplicity and DIY philosophy.
- My amazing partner, who tolerated me going off on this tangent instead of doing more important stuff.

## License

The editor is in the public domain under the MIT license. You can do whatever with it. Attribution is appreciated.