import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const [frequency, duration = "9"] = process.argv.slice(2);
const seconds = Number(duration);
if (!["997", "431", "en", "ja"].includes(frequency) || !Number.isFinite(seconds) || seconds <= 0 || seconds > 12) {
  throw new Error("Usage: node Scripts/play-test-tone.mjs 997|431|en|ja [seconds up to 12]");
}
const [port] = (await readFile("build/brave-test-profile/DevToolsActivePort", "utf8")).split("\n");
if (!/^\d+$/.test(port)) throw new Error("Missing isolated Brave debug port");
const fixtureURL = pathToFileURL(resolve(`build/tones/${frequency}.html`)).href;
const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
const fixture = targets.find(({ url, type }) => url === fixtureURL && type === "page");
if (!fixture) throw new Error(`Open test fixture ${fixtureURL} in the isolated profile`);

const browserURL = new URL(fixture.webSocketDebuggerUrl);
if (browserURL.hostname !== "127.0.0.1" || browserURL.port !== port) {
  throw new Error("The fixture must use the isolated local browser");
}
const socket = new WebSocket(browserURL);
const result = await new Promise((complete, reject) => {
  const timer = setTimeout(() => reject(new Error("Brave did not start the fixture")), 5000);
  socket.onopen = () => socket.send(JSON.stringify({ id: 0, method: "Page.bringToFront" }));
  const play = () => socket.send(JSON.stringify({
    id: 1, method: "Runtime.evaluate",
    params: {
      expression: `(async () => {
        const audio = document.querySelector("audio");
        clearTimeout(window.stopTone);
        audio.currentTime = 0;
        await audio.play();
        window.stopTone = setTimeout(() => audio.pause(), ${seconds * 1000});
        return audio.paused === false;
      })()`,
      awaitPromise: true,
      returnByValue: true
    }
  }));
  socket.onmessage = ({ data }) => {
    const reply = JSON.parse(data);
    if (reply.id === 0) play();
    if (reply.id === 1) {
      clearTimeout(timer);
      complete(reply);
    }
  };
  socket.onerror = reject;
}).finally(() => socket.close());
if (!result.result?.result?.value) throw new Error(JSON.stringify(result));
console.log(`${new Date().toISOString()} Brave fixture ${frequency} started for up to ${seconds} s`);
