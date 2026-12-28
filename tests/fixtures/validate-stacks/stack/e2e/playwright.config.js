import { defineConfig, devices } from "@playwright/test";

export default defineConfig({
  testDir: "tests",
  forbidOnly: !!process.env.CI,
  reporter: "list",
  use: { baseURL: "http://127.0.0.1:18080" },
  projects: [{ name: "chromium", use: { ...devices["Desktop Chrome"] } }],
});
