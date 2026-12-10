# InnoWOF

## Usage

Place `InnoWOF.iss` next to your installer script and include it before your `[Code]` section. Add `AfterInstall: InnoWOFQueueFile` to each `[Files]` entry you want Setup to compress. By default, Setup attempts LZX compression on queued files after installation.

```iss
#include "InnoWOF.iss"

[Files]
Source: "payload\*"; DestDir: "{app}"; Flags: recursesubdirs; AfterInstall: InnoWOFQueueFile
```

### Opt-in compression

To add **Compress application files to save disk space** to the **Select Additional Tasks** page, define `InnoWOFCompressionTask` before the include.

```iss
#define InnoWOFCompressionTask
#include "InnoWOF.iss"
```

Use the same `[Files]` entries shown above. Setup installs the files either way and runs compression only when the user selects the task. The checkbox starts unchecked on a fresh install. On upgrades, Setup remembers the previous selection when `UsePreviousTasks=yes` (the Inno Setup default).

For silent installs, pass `/MERGETASKS="innowofcompress"` to select compression or `/MERGETASKS="!innowofcompress"` to clear it. To translate the checkbox, add a language-specific `InnoWOFCompressionTaskCaption` entry to your installer's `[CustomMessages]` section.
