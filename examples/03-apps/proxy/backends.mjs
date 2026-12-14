import {createServer} from "node:http";

for (const [service, port] of [["logs", 8081], ["cloud", 8082]]) {
  createServer((request, response) => {
    response.setHeader("Content-Type", "application/json");
    response.end(JSON.stringify({service, port, path: request.url}) + "\n");
  }).listen(port, "127.0.0.1", () => console.log(service, port));
}
