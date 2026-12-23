// Files the feedback sent from Kindle Fetch as issues, as a GitHub App's bot, so that nobody needs an account to send it.
// See "Feedback" in DEVELOPMENT.md for setting it up.

import { KINDS, PER_ADDRESS, PER_DAY, issue, network } from "./report.js";

const DAY = 24 * 60 * 60 * 1000;
// how long each part can be, in characters (GitHub's issues can have 65536)
const MAX_TEXT = 4000;
const MAX_DETAILS = 40000;
const MAX_REQUEST = 200000;

export default {
    async fetch(request, env) {
        if (request.method !== "POST") {
            return Response.json({ error: "nothing here" }, { status: 404 });
        }
        if (Number(request.headers.get("Content-Length")) > MAX_REQUEST) {
            return Response.json({ error: "too long" }, { status: 413 });
        }
        let form;
        try {
            form = await request.formData();
        } catch {
            return Response.json({ error: "not a form" }, { status: 400 });
        }
        const field = (name) => String(form.get(name) ?? "").replace(/\r\n?/g, "\n").trim();
        const report = {
            id: field("id"),
            kind: field("kind"),
            text: field("text").slice(0, MAX_TEXT),
            details: field("details").slice(0, MAX_DETAILS),
        };
        if (!/^[0-9a-f]{16,64}$/.test(report.id) || !Object.hasOwn(KINDS, report.kind) || !report.text) {
            return Response.json({ error: "incomplete" }, { status: 400 });
        }
        report.address = await hidden(network(request.headers.get("CF-Connecting-IP") ?? ""), env);
        // (one for everyone, so that both limits are counted in one place, a report at a time)
        const reports = env.REPORTS.get(env.REPORTS.idFromName("reports"));
        return reports.fetch("https://reports/", { method: "POST", body: JSON.stringify(report) });
    },
};

// the reports of the last 24 hours, each as { id, address, at, number }, its address hidden, and nothing older
export class Reports {
    constructor(state, env) {
        this.storage = state.storage;
        this.env = env;
        // those being filed, by id, for one sent again meanwhile to wait for
        this.filing = new Map();
    }

    async fetch(request) {
        const report = await request.json();
        if (!this.filing.has(report.id)) {
            this.filing.set(
                report.id,
                this.file(report).finally(() => this.filing.delete(report.id)),
            );
        }
        const { status, ...answer } = await this.filing.get(report.id);
        return Response.json(answer, { status });
    }

    async file({ address, id, ...report }) {
        const sent = await this.recent();
        const before = sent.find((other) => other.id === id);
        // sent again, as its answer didn't arrive
        if (before?.number) {
            return { status: 200, number: before.number };
        }
        if (!before) {
            const theirs = sent.filter((other) => other.address === address);
            const full = theirs.length >= PER_ADDRESS ? theirs : sent.length >= PER_DAY ? sent : null;
            if (full) {
                const wait = Math.ceil((full[0].at + DAY - Date.now()) / 1000);
                return { status: 429, error: full === theirs ? "address limit" : "daily limit", wait };
            }
            // (counted before it's filed, as others can be sent meanwhile)
            await this.save([...sent, { id, address, at: Date.now() }]);
        }
        try {
            const number = await createIssue(report, this.env);
            await this.save((await this.recent()).map((other) => (other.id === id ? { ...other, number } : other)));
            return { status: 200, number };
        } catch (error) {
            console.error(error.message);
            await this.save((await this.recent()).filter((other) => other.id !== id));
            return { status: 502, error: "GitHub didn't take it" };
        }
    }

    async recent() {
        const sent = (await this.storage.get("sent")) ?? [];
        return sent.filter((report) => report.at > Date.now() - DAY);
    }

    async save(sent) {
        await this.storage.put("sent", sent);
        await this.storage.setAlarm(Date.now() + DAY);
    }

    // (a day after the last was sent, when they're all too old)
    async alarm() {
        await this.storage.deleteAll();
    }
}

// an address as a code that only tells whether another is the same, as nobody's is kept
async function hidden(address, env) {
    const encoder = new TextEncoder();
    const secret = encoder.encode(env.GITHUB_APP_KEY || "none");
    const key = await crypto.subtle.importKey("raw", secret, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    return base64url(await crypto.subtle.sign("HMAC", key, encoder.encode(address)));
}

// file a report as an issue, as the GitHub App's bot, returning its number
async function createIssue(report, env) {
    const repository = `/repos/${env.REPOSITORY}`;
    const app = await appToken(env);
    const installation = await github(env, app, "GET", `${repository}/installation`);
    const { token } = await github(env, app, "POST", `/app/installations/${installation.id}/access_tokens`, {
        permissions: { issues: "write" },
    });
    const { number } = await github(env, token, "POST", `${repository}/issues`, issue(report));
    return number;
}

async function github(env, token, method, path, body) {
    const response = await fetch((env.GITHUB_API ?? "https://api.github.com") + path, {
        method,
        headers: {
            Authorization: `Bearer ${token}`,
            Accept: "application/vnd.github+json",
            "User-Agent": "kindlefetch-feedback",
            "X-GitHub-Api-Version": "2022-11-28",
        },
        body: body && JSON.stringify(body),
        signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) {
        throw new Error(`${method} ${path}: HTTP ${response.status} ${(await response.text()).slice(0, 300)}`);
    }
    return response.json();
}

// what the app shows it's itself by for the next few minutes, signed with its key
async function appToken(env) {
    const encoder = new TextEncoder();
    const der = Uint8Array.from(atob(env.GITHUB_APP_KEY.replace(/-----[^-]+-----|\s/g, "")), (c) => c.charCodeAt(0));
    const algorithm = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" };
    const key = await crypto.subtle.importKey("pkcs8", der, algorithm, false, ["sign"]);
    const now = Math.floor(Date.now() / 1000);
    // (from a minute ago, in case GitHub's clock is behind)
    const parts = [
        { alg: "RS256", typ: "JWT" },
        { iat: now - 60, exp: now + 300, iss: env.GITHUB_APP_ID },
    ];
    const claims = parts.map((part) => base64url(encoder.encode(JSON.stringify(part)))).join(".");
    return `${claims}.${base64url(await crypto.subtle.sign(algorithm.name, key, encoder.encode(claims)))}`;
}

function base64url(bytes) {
    return btoa(String.fromCharCode(...new Uint8Array(bytes)))
        .replace(/\+/g, "-")
        .replace(/\//g, "_")
        .replace(/=+$/, "");
}
