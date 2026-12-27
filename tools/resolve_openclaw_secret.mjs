// Private pipe adapter: stdout is consumed only by the Python gateway, never a log.
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL} from 'node:url';

try {
  const [packageRoot, configPath] = process.argv.slice(2);
  const reference = JSON.parse(fs.readFileSync(0, 'utf8'));
  if (reference.source !== 'store') throw new Error('Unsupported reference');
  const config = JSON.parse(fs.readFileSync(configPath, 'utf8'));
  // Use the installed public SDK to honor its store ownership and resolution rules.
  const sdk = await import(pathToFileURL(path.join(packageRoot, 'dist/plugin-sdk/secret-ref-runtime.js')).href);
  const values = await sdk.resolveSecretRefValues([reference], {config, env: process.env});
  const token = values.values().next().value;
  if (typeof token !== 'string' || !token.trim()) throw new Error('Empty credential');
  process.stdout.write(JSON.stringify({token}));
} catch {
  process.stderr.write('OpenClaw credential resolution failed\n');
  process.exitCode = 1;
}
