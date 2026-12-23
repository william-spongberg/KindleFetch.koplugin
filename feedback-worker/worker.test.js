import { test, beforeEach, afterEach, mock } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, verify } from "node:crypto";
import worker, { Reports } from "./worker.js";
import { PER_ADDRESS, PER_DAY, network, plain, issue } from "./report.js";

const keys = generateKeyPairSync("rsa", { modulusLength: 2048 });
const HOUR = 60 * 60 * 1000;
let env, stored, issues, github, realFetch;

beforeEach(() => {
    mock.timers.enable({ apis: ["Date"], now: Date.parse("2026-12-23T12:00:00Z") });
    stored = new Map();
    issues = [];
    // how GitHub answers a request to file an issue, changed by a test
    github = () => Response.json({ number: issues.length }, { status: 201 });
    realFetch = globalThis.fetch;
    globalThis.fetch = async (url, options) => {
        const path = new URL(url).pathname;
        const token = options.headers.Authorization.replace("Bearer ", "");
        if (path.endsWith("/issues")) {
            assert.equal(token, "for-issues");
            issues.push(JSON.parse(options.body));
            return github();
        }
        // the app's own requests, signed with its key
        const [head, claims, signature] = token.split(".");
        assert.ok(verify("sha256", `${head}.${claims}`, keys.publicKey, Buffer.from(signature, "base64url")));
        assert.equal(JSON.parse(Buffer.from(claims, "base64url")).iss, "123");
        if (path === "/repos/someone/books/installation") {
            return Response.json({ id: 7 });
        }
        assert.equal(path, "/app/installations/7/access_tokens");
        assert.deepEqual(JSON.parse(options.body), { permissions: { issues: "write" } });
        return Response.json({ token: "for-issues" }, { status: 201 });
    };
    const storage = {
        get: async (key) => structuredClone(stored.get(key)),
        put: async (key, value) => void stored.set(key, structuredClone(value)),
        setAlarm: async (at) => void stored.set("alarm", at),
        deleteAll: async () => stored.clear(),
    };
    env = {
        REPOSITORY: "someone/books",
        GITHUB_APP_ID: "123",
        GITHUB_APP_KEY: keys.privateKey.export({ type: "pkcs8", format: "pem" }),
    };
    const reports = new Reports({ storage }, env);
    env.REPORTS = {
        idFromName: (name) => name,
        get: () => ({ fetch: (url, options) => reports.fetch(new Request(url, options)) }),
    };
    env.alarm = () => reports.alarm();
});

afterEach(() => {
    mock.timers.reset();
    globalThis.fetch = realFetch;
});

let ids = 0;
async function send(fields = {}, address = "203.0.113.5") {
    const id = (++ids).toString(16).padStart(16, "0");
    const body = new URLSearchParams({ id, kind: "problem", text: "It broke", details: "Kindle Fetch 1.0", ...fields });
    const headers = { "CF-Connecting-IP": address };
    const response = await worker.fetch(new Request("https://worker/", { method: "POST", body, headers }), env);
    return { status: response.status, ...(await response.json()) };
}

test("files a report as an issue, and says which", async () => {
    assert.deepEqual(await send({ text: "It broke\r\nwhen I searched" }), { status: 200, number: 1 });
    assert.equal(issues[0].title, "Bug: It broke");
    assert.deepEqual(issues[0].labels, ["bug"]);
    assert.match(issues[0].body, /^It broke {2}\nwhen I searched\n\n<details>.*\n\n```\nKindle Fetch 1\.0\n```\n<\/details>/);

    await send({ kind: "idea", text: "Audiobooks" });
    assert.equal(issues[1].title, "Idea: Audiobooks");
    assert.deepEqual(issues[1].labels, ["enhancement"]);
});

test("takes three from an address in 24 hours, saying how long until the next", async () => {
    for (let i = 0; i < PER_ADDRESS; i++) {
        assert.equal((await send()).status, 200);
        mock.timers.tick(HOUR);
    }
    assert.deepEqual(await send(), { status: 429, error: "address limit", wait: (24 - 3) * 60 * 60 });
    assert.equal((await send({}, "203.0.113.6")).status, 200);

    mock.timers.tick(21 * HOUR);
    assert.equal((await send()).status, 200);
    assert.equal((await send()).status, 429);
    assert.equal(issues.length, 5);
});

test("counts the reports sent at once", async () => {
    const answers = await Promise.all([1, 2, 3, 4, 5].map(() => send()));
    assert.deepEqual(answers.map(({ status }) => status).sort(), [200, 200, 200, 429, 429]);
});

test("takes only so many from everyone in 24 hours", async () => {
    for (let i = 0; i < PER_DAY; i++) {
        assert.equal((await send({}, `198.51.100.${i}`)).status, 200);
    }
    assert.equal((await send({}, "203.0.113.5")).error, "daily limit");
});

test("files a report sent again only once, as when its answer didn't arrive", async () => {
    const id = "abcdef0123456789";
    const [first, second] = await Promise.all([send({ id }), send({ id })]);
    assert.equal(first.number, second.number);
    assert.equal((await send({ id })).number, first.number);
    assert.equal(issues.length, 1);
});

test("doesn't count a report GitHub didn't take", async (t) => {
    t.mock.method(console, "error", () => {});
    const works = github;
    github = () => new Response("down", { status: 503 });
    for (let i = 0; i < 5; i++) {
        assert.equal((await send()).status, 502);
    }
    github = works;
    assert.equal((await send()).status, 200);
});

test("keeps nobody's address, and nothing at all after a day", async () => {
    await send();
    assert.doesNotMatch(JSON.stringify([...stored]), /203\.0\.113/);
    assert.equal(stored.get("alarm"), Date.now() + 24 * HOUR);
    await env.alarm();
    assert.equal(stored.size, 0);
});

test("refuses what isn't a report", async () => {
    assert.equal((await send({ text: "  \n " })).status, 400);
    assert.equal((await send({ kind: "constructor" })).status, 400);
    assert.equal((await send({ id: "1" })).status, 400);
    assert.equal((await worker.fetch(new Request("https://worker/"), env)).status, 404);
    const json = new Request("https://worker/", { method: "POST", body: "{}" });
    assert.equal((await worker.fetch(json, env)).status, 400);
    const headers = { "Content-Length": "300000" };
    assert.equal((await worker.fetch(new Request("https://worker/", { method: "POST", body: "a", headers }), env)).status, 413);
    assert.equal(issues.length, 0);
});

test("takes a home's IPv6 addresses for one", () => {
    assert.equal(network("2001:db8:1:2:3:4:5:6"), network("2001:0DB8:0001:2::9"));
    assert.notEqual(network("2001:db8:1:2::1"), network("2001:db8:1:3::1"));
    assert.equal(network("2001:db8::1"), "2001:db8:0:0");
    assert.equal(network("::1"), "0:0:0:0");
    assert.equal(network("203.0.113.5"), "203.0.113.5");
});

test("leaves nothing in a report for GitHub to act on", () => {
    const text = plain("@someone #12 https://bad.example www.bad.example ![x](y) <img src=x> `code` # big");
    for (const live of [/@s/, /#1/, /https:/, /www\\?\./, /(^|[^\\])[![\]`]/, /</]) {
        assert.doesNotMatch(text, live);
    }
    const { title, body } = issue({ kind: "problem", text: "é".repeat(100), details: "a ```` b" });
    assert.equal(title, `Bug: ${"é".repeat(69)}…`);
    assert.match(body, /\n`````\na ```` b\n`````\n/);
});
