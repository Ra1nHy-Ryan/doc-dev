// Exercise the exact diagnosis available in the installed skill.
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
const script = fileURLToPath(new URL('../skills/doc-dev/scripts/doctor.ps1', import.meta.url));
const proc = spawnSync('pwsh', ['-NoProfile', '-File', script], {stdio: 'inherit', windowsHide: true, timeout: 30000});
if (proc.error) throw proc.error;
process.exitCode = proc.status ?? 1;
