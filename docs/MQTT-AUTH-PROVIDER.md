# Local MQTT identity provider

The public repository deliberately does not include device-specific credential extraction. This avoids publishing authentication material or instructions that could expose a GCUBridge instance.

Create this file only on your own PC:

```text
%LOCALAPPDATA%\YAOSHI-AutoMode\private\Get-MqttIdentity.ps1
```

The switcher invokes it with the named parameter `-BridgePath`, containing the path to the locally installed `GCUBridge.exe`. It must return an object with three non-empty string properties:

- `ClientId`
- `Username`
- `Password`

Example contract only (not a working provider and contains no credentials):

```powershell
param([string]$BridgePath)
throw 'Configure a device-local MQTT identity provider. Do not put credentials in this example.'
```

The provider must obtain authorization only from the locally installed vendor software, must connect only to the local broker, and must never log or print credentials. Keep the file private: the repository `.gitignore` excludes the entire `private/` directory.

Without this provider, `status`, `office`, `balanced`, and `turbo` fail closed before sending any MQTT packet.
