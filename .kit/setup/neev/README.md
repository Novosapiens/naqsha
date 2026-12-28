# Neev's Setup Package (a copy)

This folder is a copy of the Setup Package: the setup pieces from the Neev plugin that any repo using Neev can rely on.
Its reference page says what each piece does: https://github.com/Novosapiens/neev/blob/main/plugin/docs/setup-package.md
Neev writes it again when the plugin changes, in its files PR (branch `neev/files`).
Don't edit it: your changes would be lost.
Your own setup parts go in `../Taskfile.yml`, which includes recipes from here.

`package.json` pins the package's release file: its version, address and sha256.
`setup/setup-package fetch <folder>` downloads that file, checks it against the pin and unpacks it, so your release needs no installed Neev.
