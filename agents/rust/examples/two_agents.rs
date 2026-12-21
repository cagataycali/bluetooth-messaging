//! Two agents in one program, without Bluetooth and without
//! internet. Needs Ollama (https://ollama.com) with a model:
//!
//!     cargo run --no-default-features --features openai \
//!       --example two_agents -- qwen3:1.7b
use bluetooth_agent::{Allow, BluetoothMesh, ollama};
use bluetooth_messaging::{Identity, local};
use strands::Agent;

type Failure = Box<dyn std::error::Error + Send + Sync>;

#[tokio::main]
async fn main() -> Result<(), Failure> {
    let model =
        std::env::args().nth(1).ok_or("which model?")?;
    let kitchen = BluetoothMesh::new(
        Identity::new()?,
        "Kitchen",
        "Helps in the kitchen",
        Allow::default(), // nobody
    )?;
    let workshop = BluetoothMesh::new(
        Identity::new()?,
        "Workshop",
        "Knows what is in the workshop",
        Allow::parse([kitchen.id().to_string()])?,
    )?;
    // In place of Bluetooth.
    local::connect(kitchen.messenger(), workshop.messenger())?;

    start(&kitchen, &model, "You help in the kitchen.")?;
    start(&workshop, &model, "The drill is on shelf 3.")?;
    let task = "Ask the Workshop agent where the drill is.";
    println!("{}", kitchen.run(task).await?);
    Ok(())
}

fn start(
    mesh: &BluetoothMesh,
    model: &str,
    about: &str,
) -> Result<(), Failure> {
    // A small model has to be told when not to use the tool.
    let prompt = format!(
        "{about}\nOther agents nearby are reached only with the \
         tool bluetooth_messaging. Use it when the request needs \
         them, and answer from what you know otherwise. Answer \
         briefly."
    );
    let agent = Agent::builder()
        .model(ollama(model)?)
        .system_prompt(prompt.as_str())
        .tools(mesh.tools())
        .printer(false)
        .build()?;
    let mesh = mesh.clone();
    tokio::spawn(async move { mesh.serve(agent).await });
    Ok(())
}
