# uinput.ko: MagicX Zero28 virtual input (out-of-tree)

The Zero28 runs its stock kernel (4.9.191, `#1 SMP PREEMPT Wed Jan 29 05:14:51 UTC 2025`),
which was built without `CONFIG_INPUT_UINPUT`. Without `/dev/uinput`, muinput cannot create
`muOS-Keys`, so only the D-pad works (as arrow keys).

`script/device/module.sh` loads this module in the `mgx*` case before starting muinput. It
only loads when `uname -v` matches the build above; a different kernel logs a warning and
input falls back to the D-pad only.

## How it was built

- Source: mainline Linux 4.9.191, `drivers/input/misc/uinput.c`, unmodified.
- Config: the kernel's own config (from its embedded `IKCFG`), with `CONFIG_INPUT_UINPUT=m`.
  `MODVERSIONS` is off in that kernel, so no symbol CRCs are needed.
- Compiler: aarch64 gcc 13.3, `HOSTCFLAGS=-fcommon` for the 4.9 host tools.
- Stripped with `--strip-debug`.

Layout check: `input-polldev.ko` rebuilt the same way matches the one the kernel ships,
with 389 instructions, the same structure offsets and a 0x280 `struct module`.

If the Zero28 kernel is rebuilt, either enable `CONFIG_INPUT_UINPUT=y` and delete this
directory and the `mgx*` uinput block in `module.sh`, or rebuild this module against the
new config and update `UINPUT_BUILD`.
