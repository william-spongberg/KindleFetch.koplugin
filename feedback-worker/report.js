// What a report can be, how many are taken, and the issue it becomes (apart from worker.js, as Cloudflare takes all that
// exports for a part of the Worker).

// how many reports can be sent in 24 hours: from one address, and from everyone, whoever is flooding it
// (which the plugin says too, once it's reached)
export const PER_ADDRESS = 3;
export const PER_DAY = 50;

export const KINDS = {
    problem: { title: "Bug", label: "bug" },
    idea: { title: "Idea", label: "enhancement" },
};

// the network an address is on: an IPv6 one's first half, as a device can have any of the rest
export function network(address) {
    if (!address.includes(":")) {
        return address;
    }
    const [start, end] = address.split("::");
    const groups = start ? start.split(":") : [];
    if (end !== undefined) {
        const last = end ? end.split(":") : [];
        groups.push(...Array(Math.max(0, 8 - groups.length - last.length)).fill("0"), ...last);
    }
    return groups
        .slice(0, 4)
        .map((group) => group.replace(/^0+(?=.)/, "").toLowerCase())
        .join(":");
}

// text as it was typed, with nothing in it that GitHub makes a link, a picture, a mention or a heading of
export function plain(text) {
    return text
        .replace(/[\\`*_{}[\]()#+\-.!|~>]/g, "\\$&")
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/@/g, "@\u200b")
        .replace(/\\#(?=\w)/g, "\\#\u200b")
        .replace(/(https?|www|ftp|mailto)(?=:|\\\.)/gi, (scheme) => scheme[0] + "\u200b" + scheme.slice(1))
        .replace(/\n/g, "  \n");
}

export function issue({ kind, text, details }) {
    const { title, label } = KINDS[kind];
    const [first] = text.split("\n");
    const letters = [...first];
    const short = letters.length > 70 ? letters.slice(0, 69).join("").trimEnd() + "…" : first;
    // (a fence longer than any in it, or it'd end there)
    const fence = "`".repeat(Math.max(2, ...[...details.matchAll(/`+/g)].map(([ticks]) => ticks.length)) + 1);
    const known = details && `\n\n<details><summary>From the device</summary>\n\n${fence}\n${details}\n${fence}\n</details>`;
    return {
        title: `${title}: ${short}`,
        body: `${plain(text)}${known}\n\n<sub>Sent from Kindle Fetch. Whoever sent it may not see replies.</sub>`,
        labels: [label],
    };
}
