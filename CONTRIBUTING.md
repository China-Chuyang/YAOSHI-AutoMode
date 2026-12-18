# Contributing

1. Keep changes compatible with Windows PowerShell 5.1 unless documented otherwise.
2. Do not add user-specific game lists, machine paths, serial numbers, logs, packet captures, or vendor binaries.
3. Do not hard-code MQTT passwords, client secrets, or extracted authentication values.
4. Keep mode switching read-only with respect to EC/BIOS; do not add direct EC/BIOS writes.
5. Include device model, Control Center version, GCUBridge version, and test results when reporting compatibility. Never include raw authentication traffic.
6. Run the Windows validation workflow before submitting a pull request.
