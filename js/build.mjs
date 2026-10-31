// Bundles the Paseo SDK + facade into one IIFE for JavaScriptCore.
import { build } from "esbuild";
import { readFileSync, statSync } from "node:fs";

const sdkVersion = JSON.parse(readFileSync(new URL("package.json", import.meta.url))).dependencies["@getpaseo/client"];

const outfile = new URL("../Sources/PaseoCore/Resources/paseo-bridge.js", import.meta.url).pathname;

await build({
  entryPoints: [new URL("src/bridge.ts", import.meta.url).pathname],
  outfile,
  bundle: true,
  format: "iife",
  platform: "neutral",
  mainFields: ["module", "main"],
  conditions: ["browser", "import", "default"],
  target: "es2020",
  minify: true,
  legalComments: "none",
  // tweetnacl only falls back to Node's crypto when `self.crypto` is missing.
  alias: {
    crypto: "./src/no-node.ts",
    "@getpaseo/protocol/validation/ws-outbound": "./src/ws-outbound-validation.ts",
  },
  define: { "process.env.NODE_ENV": '"production"', __SDK_VERSION__: JSON.stringify(sdkVersion) },
  logLevel: "warning",
});

console.log(`paseo-bridge.js ${(statSync(outfile).size / 1024).toFixed(1)} KiB`);
