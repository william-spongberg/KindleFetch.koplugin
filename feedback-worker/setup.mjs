// Puts the Worker on Cloudflare and creates the GitHub App it files issues as. Run once: node feedback-worker/setup.mjs
// Opens the pages to approve each on. The app's key only goes to Cloudflare, and isn't kept here.

import { createPrivateKey, randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { dirname } from "node:path";
import { fileURLToPath } from "node:url";

const folder = dirname(fileURLToPath(import.meta.url));
const { REPOSITORY } = JSON.parse(readFileSync(`${folder}/wrangler.jsonc`, "utf8")).vars;
const PORT = 8790;

function wrangler(args, input) {
    return new Promise((resolve, reject) => {
        const child = spawn("npx", ["-y", "wrangler@4", ...args], {
            cwd: folder,
            stdio: [input ? "pipe" : "inherit", "pipe", "inherit"],
        });
        let output = "";
        child.stdout.on("data", (data) => {
            output += data;
            process.stdout.write(data);
        });
        child.on("close", (code) => (code ? reject(new Error(`wrangler ${args[0]} failed`)) : resolve(output)));
        if (input) {
            child.stdin.end(input);
        }
    });
}

function open(url) {
    console.log(`\nOpening ${url}\n(open it yourself if nothing happens)`);
    const command = { darwin: "open", win32: "explorer" }[process.platform] ?? "xdg-open";
    spawn(command, [url], { stdio: "ignore", detached: true })
        .on("error", () => {})
        .unref();
}

// have GitHub create the app, on its own page, which then comes back here with a code to get its key with
function createApp() {
    const state = randomUUID();
    const manifest = {
        name: "Kindle Fetch feedback",
        url: `https://github.com/${REPOSITORY}`,
        description: "Files the feedback sent from Kindle Fetch",
        redirect_url: `http://localhost:${PORT}/created`,
        hook_attributes: { url: "https://example.com", active: false },
        public: false,
        default_permissions: { issues: "write" },
        default_events: [],
    };
    const page = `<!DOCTYPE html><title>Kindle Fetch feedback</title>
<form action="https://github.com/settings/apps/new?state=${state}" method="post">
<input type="hidden" name="manifest" value="${JSON.stringify(manifest).replace(/&/g, "&amp;").replace(/"/g, "&quot;")}">
<button>Continue to GitHub</button></form><script>document.forms[0].submit()</script>`;
    return new Promise((resolve, reject) => {
        const server = createServer(async (request, response) => {
            const url = new URL(request.url, `http://localhost:${PORT}`);
            response.setHeader("Content-Type", "text/html; charset=utf-8");
            if (url.pathname !== "/created") {
                response.end(page);
                return;
            }
            if (url.searchParams.get("state") !== state) {
                response.writeHead(400).end("This isn't the page that was opened");
                return;
            }
            response.end("Created. Go back to the terminal.");
            server.close();
            const code = encodeURIComponent(url.searchParams.get("code"));
            const answer = await fetch(`https://api.github.com/app-manifests/${code}/conversions`, {
                method: "POST",
                headers: { Accept: "application/vnd.github+json", "User-Agent": "kindlefetch-feedback" },
            });
            if (answer.ok) {
                resolve(await answer.json());
            } else {
                reject(new Error(`GitHub didn't give the app's key: HTTP ${answer.status}`));
            }
        });
        server.on("error", reject);
        server.listen(PORT, "localhost", () => open(`http://localhost:${PORT}/`));
    });
}

const deployed = await wrangler(["deploy"]);
const app = await createApp();
const secrets = {
    GITHUB_APP_ID: String(app.id),
    // (as the Worker reads it, rather than as GitHub gives it)
    GITHUB_APP_KEY: createPrivateKey(app.pem).export({ type: "pkcs8", format: "pem" }),
};
await wrangler(["secret", "bulk"], JSON.stringify(secrets));
open(`${app.html_url}/installations/new`);
console.log(`
Install the app on ${REPOSITORY} only, on the page that opened.
Then set Feedback.URL in kindlefetch.koplugin/ui/feedback.lua to:
${deployed.match(/https:\/\/\S+\.workers\.dev/)?.[0] ?? "the Worker's address above"}`);
