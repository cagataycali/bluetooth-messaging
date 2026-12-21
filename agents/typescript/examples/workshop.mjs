// The smallest agent in the mesh. Needs the ID of a peer that may ask it: node workshop.mjs <ID>
import { Agent } from "@strands-agents/sdk";
import { BluetoothMesh } from "strands-bluetooth-messaging";

const mesh = new BluetoothMesh({ name: "Workshop", allow: process.argv.slice(2), does: "Knows what is in the workshop" });

// Without a model the SDK uses Amazon Bedrock. Without internet, use a model on this machine (needs: npm install openai):
//     import { OpenAIModel } from "@strands-agents/sdk/models/openai";
//     const model = new OpenAIModel({ api: "chat", modelId: "qwen3:1.7b", params: { max_tokens: 2048 }, apiKey: "ollama", clientConfig: { baseURL: "http://localhost:11434/v1" } });
const agent = new Agent({ tools: [mesh.tool], systemPrompt: "You look after the workshop. The drill is on shelf 3. Answer briefly." });

// Every tool you add here can be used by everybody on the allow list, in the words they choose.
await mesh.start(agent);
console.log("My ID, for the allow list of the others:", mesh.id);
await mesh.serve(agent);
