# OTP Codes — BarShelf widget

Your [OTPeek](https://github.com/jiunbae/otpeek) TOTP codes in the macOS
menu bar via [BarShelf](https://github.com/Open330/barshelf), a scriptable
menu-bar widget platform.

Each account shows its service favicon, issuer/name, a live countdown ring,
and a one-tap copy that auto-clears the clipboard after 30s. Codes are read
from the OTPeek vault (`otpeek code … --json`) and are never logged or
cached to disk.

## Install

Requires the [`otpeek`](https://github.com/jiunbae/otpeek) CLI and a vault at
its default location that the CLI can open without asking. Run `otpeek list`
once in a terminal and enter the master password: the CLI then keeps the vault
key in the Keychain, and the widget opens the vault with it. If
`OTPEEK_VAULT_PASSWORD` is set, the CLI uses that password instead and saves
nothing, so unset it for this step. The widget does not see variables that only
your shell sets.

```bash
bsf install https://github.com/jiunbae/otpeek/tree/main/widgets/otpeek
```

Or the deep link (BarShelf must be installed):

```text
barshelf://install?url=https%3A%2F%2Fgithub.com%2Fjiunbae%2Fotpeek%2Ftree%2Fmain%2Fwidgets%2Fotpeek
```
