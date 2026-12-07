# InnoWOF

## Usage

```iss
#include "InnoWOF.iss"

[Files]
Source: "payload\*"; DestDir: "{app}"; Flags: recursesubdirs; AfterInstall: InnoWOFQueueFile
```