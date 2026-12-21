//! An agent in the Bluetooth mesh, for the terminal. It answers those on the allow list, and you, when you type.
use std::path::PathBuf;
use std::process::exit;
use std::sync::Arc;

use bluetooth_agent::{Allow, BluetoothMesh};
use bluetooth_messaging::{Identity, bluetooth};
use strands::{Agent, Model};
use tokio::sync::mpsc;

const USAGE: &str =
    "usage: bluetooth-agent --name NAME --model PROVIDER/MODEL [--allow ID]... [--does TEXT] [--identity FILE] [--prompt TEXT]

  --model     ollama/qwen3:1.7b    a model on this machine, works without internet
              anthropic/MODEL      with ANTHROPIC_API_KEY
              openai/MODEL         with OPENAI_API_KEY
              bedrock/MODEL        with AWS credentials, if built with --features bedrock
  --allow     the ID of a peer that may use this agent, or * for everybody; without it nobody may
  --does      one sentence about the agent, which everybody nearby can read
  --identity  the private key, created on first use; every agent on a machine needs its own
              (default: ~/.config/bluetooth-messaging/agent)
  --prompt    the system prompt";

type Failure = Box<dyn std::error::Error + Send + Sync>;

#[tokio::main]
async fn main() {
    if let Err(e) = run().await {
        eprintln!("{e}");
        exit(1);
    }
    exit(0); // the thread that reads the keyboard would keep the runtime waiting
}

async fn run() -> Result<(), Failure> {
    let (mut name, mut does, mut model, mut allow) = (None, String::new(), None, Vec::new());
    let mut prompt = "You help the people and agents nearby. Answer briefly.".to_owned();
    let mut identity = std::env::home_dir().unwrap_or_default().join(".config/bluetooth-messaging/agent");
    let mut args = std::env::args().skip(1);
    while let Some(flag) = args.next() {
        let value = args.next().ok_or(USAGE)?;
        match flag.as_str() {
            "--name" => name = Some(value),
            "--model" => model = Some(value),
            "--allow" => allow.push(value),
            "--does" => does = value,
            "--identity" => identity = PathBuf::from(value),
            "--prompt" => prompt = value,
            _ => return Err(USAGE.into()),
        }
    }
    let (name, model) = (name.ok_or(USAGE)?, choose_model(&model.ok_or(USAGE)?)?);

    let mesh = BluetoothMesh::new(Identity::load(identity)?, &name, &does, Allow::parse(allow)?)?;
    println!("My ID, for the allow list of the others: {}", mesh.id());
    bluetooth::start(mesh.messenger()).await?;

    // Every tool you add here can be used by everybody on the allow list, in the words they choose.
    let agent = Agent::builder().model(model).system_prompt(prompt.as_str()).tools(mesh.tools()).printer(false).build()?;
    tokio::spawn(answer_the_owner(mesh.clone()));
    tokio::select! {
        result = mesh.serve(agent) => result?,
        _ = tokio::signal::ctrl_c() => {}
    }
    mesh.stop().await;
    Ok(())
}

async fn answer_the_owner(mesh: BluetoothMesh) {
    let (sender, mut lines) = mpsc::channel(1);
    std::thread::spawn(move || std::io::stdin().lines().map_while(Result::ok).try_for_each(|l| sender.blocking_send(l)));
    while let Some(line) = lines.recv().await {
        if !line.trim().is_empty() {
            println!("{}", mesh.run(&line).await.unwrap_or_else(|e| format!("Sorry: {e}")));
        }
    }
}

fn choose_model(wanted: &str) -> Result<Arc<dyn Model>, Failure> {
    let (provider, id) = wanted.split_once('/').ok_or(USAGE)?;
    Ok(match provider {
        #[cfg(feature = "openai")]
        "ollama" => Arc::new(bluetooth_agent::ollama(id)?),
        #[cfg(feature = "openai")]
        "openai" => Arc::new(strands::models::openai::OpenAIModel::builder().model_id(id).build()?),
        #[cfg(feature = "anthropic")]
        "anthropic" => Arc::new(strands::models::anthropic::AnthropicModel::builder().model_id(id).build()?),
        #[cfg(feature = "bedrock")]
        "bedrock" => Arc::new(strands::models::bedrock::BedrockModel::builder().model_id(id).build()),
        _ => return Err(format!("this build knows no provider {provider:?}\n\n{USAGE}").into()),
    })
}
