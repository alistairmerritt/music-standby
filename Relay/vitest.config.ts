import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: "./wrangler.toml" },
      // Short timings so the tests don't wait out real deadlines.
      miniflare: { bindings: { ACK_TIMEOUT_MS: "400", PUBLIC_BASE_URL: "https://relay.test", DEV_ENDPOINTS: "1", PAUSED_KEEP_ALIVE_MS: "300000", ACTIVITY_SONG_WAIT_MS: "600", ACTIVITY_SETTLE_MS: "400" } },
    }),
  ],
});
