// Bundles the sign-in function into one file, which Terraform zips
import { defineConfig } from "vite";

export default defineConfig({
  publicDir: false,
  ssr: { noExternal: true },
  build: {
    ssr: "out/lambda.mjs",
    outDir: "dist-auth",
    target: "node24",
    minify: false,
    rolldownOptions: {
      external: ["@aws-sdk/client-ssm"], // part of Lambda's Node runtime
      output: { entryFileNames: "index.mjs" },
    },
  },
});
