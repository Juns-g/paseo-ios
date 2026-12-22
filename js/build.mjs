// Bundles the Paseo SDK + facade into one IIFE for JavaScriptCore.
import { build } from "esbuild";
import { readFileSync, statSync } from "node:fs";
import { deviceAuthSDK } from "./device-auth-sdk.mjs";

const sdkVersion = JSON.parse(readFileSync(new URL("package.json", import.meta.url))).dependencies["@getpaseo/client"];

const providerMetadata = {
  name: "paseo-provider-metadata",
  setup(build) {
    build.onLoad({ filter: /@getpaseo[\/]protocol[\/]dist[\/]messages\.js$/ }, ({ path }) => {
      const source = readFileSync(path, "utf8");
      // b24fc900 ProviderSnapshotEntrySchema; compact entries derive from this too.
      const anchor = '    source: z.enum(["builtin", "custom"]).optional(),';
      if (source.split(anchor).length !== 2) throw new Error("Provider snapshot schema changed");
      return { contents: source.replace(anchor, anchor + "\n    extends: z.string().optional(),"), loader: "js" };
    });
  },
};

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
  legalComments: "eof",
  plugins: [deviceAuthSDK, providerMetadata],
  // tweetnacl only falls back to Node's crypto when `self.crypto` is missing.
  alias: {
    crypto: "./src/no-node.ts",
    "@getpaseo/protocol/validation/ws-outbound": "./src/ws-outbound-validation.ts",
  },
  define: { "process.env.NODE_ENV": '"production"', __SDK_VERSION__: JSON.stringify(sdkVersion) },
  logLevel: "warning",
});

console.log(`paseo-bridge.js ${(statSync(outfile).size / 1024).toFixed(1)} KiB`);
