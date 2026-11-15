import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "fastscreen-site",
    compatibilityDate: "2026-09-30",
    assets: {
      notFoundHandling: "404-page",
    },
    domains: ["fastscreen.eduardoborges.dev"],
    observability: {
      enabled: true,
    },
  },
});
