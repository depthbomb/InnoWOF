# InnoWOF

InnoWOF is a single [Inno Setup](https://jrsoftware.org/inno-setup) include that compresses installed files with LZX using the Windows Overlay Filter (WOF).

Use it for files that rarely change. Windows [decompresses them on read](https://learn.microsoft.com/windows/win32/api/wofapi/nf-wofapi-wofsetfiledatalocation) and restores ordinary storage when they change. Compression takes time and CPU, and files such as videos or archives may save little space. Setup still needs room for the uncompressed files.

## Requirements

- **Build** with Inno Setup 7.1.x. Both x86 and x64 installers are supported.
- **Install** on an NTFS volume with [Windows 10 or Windows Server 2016 or newer](https://learn.microsoft.com/windows/win32/api/wofapi/ns-wofapi-wof_file_compression_info_v1) for compression. Setup needs access to the files. InnoWOF uses the installer's existing privileges.

## Usage

Place [`InnoWOF.iss`](InnoWOF.iss) beside your installer script. Include it before your `[Code]` section and mark each payload entry you want to compress.

```iss
#include "InnoWOF.iss"

[Files]
Source: "payload\*"; DestDir: "{app}"; Flags: recursesubdirs; AfterInstall: InnoWOFQueueFile
```

By default, Setup tries to compress every marked destination. For [embedded wildcards](https://jrsoftware.org/ishelp/topic_scriptinstall.htm), Setup calls the hook for each file and respects component choices and renames. An upgrade may also queue files Setup kept. If an entry already has an `AfterInstall` procedure, call `InnoWOFQueueFile` inside it.

### Opt-in compression

To add **Compress application files to save disk space** to the **Select Additional Tasks** page, replace the include line with these two lines.

```iss
#define InnoWOFCompressionTask
#include "InnoWOF.iss"
```

Keep the same `[Files]` entries. The checkbox starts unchecked. Upgrades reuse the [previous task selection](https://jrsoftware.org/ishelp/topic_setup_useprevioustasks.htm) by default when Setup can find the previous install's uninstall registry entry. Clearing the checkbox skips compression for this run. Files already compressed stay that way unless replaced or modified.

For silent installs, use `/MERGETASKS="innowofcompress"` to select the task or `/MERGETASKS="!innowofcompress"` to clear it.

### Manual registration

For external wildcards, extracted archives and custom copies, call `InnoWOFQueuePath` once per file after copying it and before `ssPostInstall`. This example queues a catalog by its expanded absolute filename.

```pascal
InnoWOFQueuePath(ExpandConstant('{app}\data\catalog.bin'), Is64BitInstallMode);
```

`InnoWOFQueueFile` uses the default install mode. If a system-directory entry overrides it, use a custom `AfterInstall` procedure instead and pass `True` for `64bit` or `False` for `32bit`.

```iss
[Files]
Source: "helper.dll"; DestDir: "{sys}"; Flags: 32bit; AfterInstall: Queue32BitHelper

[Code]
procedure Queue32BitHelper;
begin
  InnoWOFQueuePath(ExpandConstant(CurrentFileName), False);
end;
```

## What happens during installation

- At `ssPostInstall`, after ordinary `[Run]` entries and before the Finished page, Setup resolves the queued paths and processes each exact path once. If your app opens these files, use the [`postinstall` flag](https://jrsoftware.org/ishelp/topic_runsection.htm) to launch it afterward.
- Queue only files your installer owns. Leave out temporary files and `restartreplace` entries. Until reboot a pending replacement can still point to the old file.
- InnoWOF skips files already using LZX and can recompress supported XPRESS files. It preserves unrecognized external backing and skips non-WOF reparse points on the final file. Use trusted paths because it does not check parent directories for links.
- Compression is optional. Missing or locked files are skipped, and a file may stay uncompressed if WOF finds no savings. If WOF is unavailable or compression stops unexpectedly, Setup can still finish. Progress updates between files, so a large file can pause the display.
- Run Setup with `/LOG` and look for `InnoWOF:` to see skipped paths, per-file errors, and compression totals.

## Compatibility

InnoWOF follows [Semantic Versioning](https://semver.org/). Within 1.x, existing scripts can rely on the following names and behavior.

| Public name | Purpose |
| --- | --- |
| `InnoWOFVersion` | Public preprocessor string such as `1.0.0`. The first include determines the version and options. |
| `InnoWOFQueueFile` | Parameterless `[Files]` hook for the current destination. |
| `InnoWOFQueuePath(FileName, Path64Bit)` | Manual registration with a string path and Boolean bitness. |
| `InnoWOFCompressionTask` | Define before the first include to switch from automatic to opt-in compression. |
| `innowofcompress` | Task name used for saved preferences and command-line selection. |
| `InnoWOFPageTitle`, `InnoWOFPageDescription`, `InnoWOFFileCount` | Progress messages. Keep `%1` for the processed count and `%2` for the total. |
| `InnoWOFCompressionTaskCaption` | Checkbox text when the task is enabled. |

Translate messages with language-specific entries in `[CustomMessages]`, such as `german.InnoWOFCompressionTaskCaption=Programmdateien komprimieren` for a language named `german`. Other helpers and the exact log wording are internal.

## Tests

On x64 Windows with an NTFS temporary directory and `ISCC.exe` on your PATH, run the following in PowerShell from the repository root.

```powershell
.\tests\Run.ps1
```

Use `-Compiler 'C:\Program Files\Inno Setup 7\ISCC.exe'` to specify the compiler or `-Architecture x86` to run one architecture. The tests install under the current user's temporary directory, check WOF status and file hashes across upgrades, and run the uninstaller. Successful runs clean up their test folders. If a test fails, check the printed directory for logs.
