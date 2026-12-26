#!/usr/bin/env node

import process from "node:process";
import os from "node:os";

import { defaultRequestFilePath } from "./requests.js";
import { createCompanionServer, loadOrCreatePairingToken } from "./server.js";
import {
  defaultPairingTokenPath,
  locateSteamRoot,
  scanWorkshopLibrary,
  WALLPAPER_ENGINE_APP_ID,
} from "./steam.js";

const HELP = `Keira Steam Companion (prototype)

Usage:
  node src/cli.js serve [options]
  node src/cli.js scan [options]

Options:
  --steam-root <path>  Steam installation directory (auto-detected on Windows/macOS)
  --host <address>     Bind address (default: 127.0.0.1)
  --port <number>      TCP port (default: 43196)
  --token-file <path>  Persistent pairing token location
  --request-file <path> Persistent Workshop request queue location
  -h, --help           Show this help

Use --host 0.0.0.0 (or a specific LAN address) only on a trusted network.
`;

function parseArguments(argv) {
  const args = [...argv];
  const command = args[0] && !args[0].startsWith("-") ? args.shift() : "serve";
  const options = {
    command,
    host: "127.0.0.1",
    port: 43196,
  };

  while (args.length > 0) {
    const argument = args.shift();
    if (argument === "-h" || argument === "--help") {
      options.help = true;
      continue;
    }
    if (![
      "--steam-root",
      "--host",
      "--port",
      "--token-file",
      "--request-file",
    ].includes(argument)) {
      throw new Error(`Unknown option: ${argument}`);
    }
    if (args.length === 0) throw new Error(`Missing value for ${argument}`);
    const value = args.shift();
    if (argument === "--steam-root") options.steamRoot = value;
    if (argument === "--host") options.host = value;
    if (argument === "--token-file") options.tokenFile = value;
    if (argument === "--request-file") options.requestFile = value;
    if (argument === "--port") {
      options.port = Number(value);
      if (!Number.isInteger(options.port) || options.port < 0 || options.port > 65535) {
        throw new Error(`Invalid port: ${value}`);
      }
    }
  }
  return options;
}

function printableEndpoints(host, port) {
  if (host !== "0.0.0.0" && host !== "::") return [`http://${host}:${port}`];
  const addresses = Object.values(os.networkInterfaces())
    .flat()
    .filter((entry) => entry && !entry.internal && entry.family === "IPv4")
    .map((entry) => entry.address)
    .filter((address, index, values) => values.indexOf(address) === index)
    .sort();
  return addresses.length > 0
    ? addresses.map((address) => `http://${address}:${port}`)
    : [`http://<this-devices-LAN-address>:${port}`];
}

async function main() {
  const options = parseArguments(process.argv.slice(2));
  if (options.help) {
    process.stdout.write(HELP);
    return;
  }
  if (options.command !== "serve" && options.command !== "scan") {
    throw new Error(`Unknown command: ${options.command}`);
  }

  const steamRoot = await locateSteamRoot(options.steamRoot);
  if (options.command === "scan") {
    const scan = await scanWorkshopLibrary(steamRoot);
    process.stdout.write(`${JSON.stringify({
      protocolVersion: 1,
      appId: WALLPAPER_ENGINE_APP_ID,
      items: scan.items.map(({ root: _root, trustedRoot: _trustedRoot, ...item }) => item),
      warnings: scan.warnings,
    }, null, 2)}\n`);
    return;
  }

  const tokenFile = options.tokenFile || defaultPairingTokenPath();
  const requestFile = options.requestFile || defaultRequestFilePath();
  const token = await loadOrCreatePairingToken(tokenFile);
  const companion = createCompanionServer({ steamRoot, token, requestFile });
  const address = await companion.listen({ host: options.host, port: options.port });
  const endpoints = printableEndpoints(options.host, address.port);
  process.stdout.write([
    "Keira Companion is running.",
    ...endpoints.map((endpoint, index) => `${index === 0 ? "Endpoint" : "Alternate"}: ${endpoint}`),
    `Pairing token: ${token}`,
    `Token file: ${tokenFile}`,
    `Request file: ${requestFile}`,
    "Keep this terminal open. Press Ctrl+C to stop.",
    options.host === "127.0.0.1" || options.host === "localhost"
      ? "Only this device can connect. Pass --host 0.0.0.0 to permit LAN clients."
      : "LAN mode uses plain HTTP. Use it only on a trusted private network.",
  ].join("\n") + "\n");

  let closing = false;
  const shutDown = async () => {
    if (closing) return;
    closing = true;
    await companion.close();
  };
  process.once("SIGINT", () => void shutDown().then(() => process.exit(0)));
  process.once("SIGTERM", () => void shutDown().then(() => process.exit(0)));
}

main().catch((error) => {
  process.stderr.write(`Error: ${error.message}\n`);
  process.exitCode = 1;
});
