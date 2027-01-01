// Imported before the rest of Desktop, so these apply however it's opened

import { linkSync, mkdirSync, rmSync, writeFileSync } from "node:fs";

const stateDir = "@stateDir@";

for (const name of Object.keys(process.env)) {
  if (/^(HERMES|MATRIX)/.test(name)) delete process.env[name];
}

// Must never be ~/.hermes, as Desktop replaces a gateway that an older Hermes started there
process.env.HERMES_HOME = `${stateDir}/home`;
process.env.HERMES_MANAGED_DIR = `${stateDir}/managed`;
process.env.HERMES_DESKTOP_USER_DATA_DIR = `${stateDir}/app`;

// Once signed in, Desktop also starts a gateway on this computer, which this makes fail.
// If there were no Hermes to start, it would offer to install one
process.env.HERMES_DESKTOP_HERMES = "@false@";

// Desktop saves changes to it, so it's only created when it's missing. Linking a finished
// file means it's never left half-written, which Desktop would read as local mode
const connection = `${stateDir}/app/connection.json`;
const temporary = `${connection}.${process.pid}`;
mkdirSync(`${stateDir}/app`, { recursive: true, mode: 0o700 });
writeFileSync(
  temporary,
  JSON.stringify({
    mode: "remote",
    remote: { url: "@gatewayUrl@", authMode: "oauth" },
  }),
  { flush: true, mode: 0o600 },
);
try {
  linkSync(temporary, connection);
} catch (error) {
  if (error.code !== "EEXIST") throw error;
} finally {
  rmSync(temporary);
}
