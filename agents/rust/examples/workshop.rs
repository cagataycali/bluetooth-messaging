//! The smallest agent in the mesh. Needs the ID of a peer that may
//! ask it: cargo run --example workshop -- ID
use bluetooth_agent::{Allow, BluetoothMesh, ollama};
use bluetooth_messaging::{Identity, bluetooth};
use strands::Agent;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Who may give this agent work: the IDs after the command.
    let allow = Allow::parse(std::env::args().skip(1))?;
    let identity = Identity::load("agent-identity")?;
    let does = "Knows what is in the workshop";
    let mesh =
        BluetoothMesh::new(identity, "Workshop", does, allow)?;
    println!("My ID: {}", mesh.id());
    bluetooth::start(mesh.messenger()).await?;

    let agent = Agent::builder()
        .model(ollama("qwen3:1.7b")?)
        .system_prompt(
            "The drill is on shelf 3. Answer briefly.",
        )
        .tools(mesh.tools())
        .printer(false)
        .build()?;
    mesh.serve(agent).await?;
    Ok(())
}
