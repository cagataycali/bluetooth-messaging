use std::fmt;
use std::fs;
use std::io::{self, Write};
use std::path::Path;

use crate::core;
use crate::types::{Error, PeerId};

/// The private identity of a device: 32 random bytes from which all keys are derived. Keep them secret.
#[derive(Clone)]
pub struct Identity {
    pub(crate) seed: [u8; 32],
}

impl Identity {
    /// A new identity that is not stored anywhere.
    pub fn new() -> Result<Identity, Error> {
        let mut seed = [0; 32];
        getrandom::fill(&mut seed).map_err(|e| io::Error::other(e.to_string()))?;
        Ok(Identity { seed })
    }
    pub fn from_seed(seed: [u8; 32]) -> Identity {
        Identity { seed }
    }
    pub fn id(&self) -> PeerId {
        core::id_from_seed(&self.seed)
    }

    /// Read an identity file, creating it on first use, readable only by you. The format is the Python package's, but
    /// two programs that run at the same time need a file each.
    pub fn load(path: impl AsRef<Path>) -> Result<Identity, Error> {
        let path = path.as_ref();
        match fs::read(path) {
            Ok(bytes) => {
                let seed = bytes.try_into().map_err(|_| io::Error::other(format!("{} is not an identity file", path.display())))?;
                Ok(Identity { seed })
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                let me = Identity::new()?;
                if let Some(folder) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
                    create_private_folder(folder)?;
                }
                let mut options = fs::OpenOptions::new();
                options.write(true).create_new(true);
                #[cfg(unix)]
                std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
                options.open(path)?.write_all(&me.seed)?;
                Ok(me)
            }
            Err(e) => Err(e.into()), // never replace an identity only because it cannot be read right now
        }
    }
}

impl fmt::Debug for Identity {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Identity({})", self.id())
    }
}

fn create_private_folder(path: &Path) -> io::Result<()> {
    let mut b = fs::DirBuilder::new();
    b.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut b, 0o700);
    b.create(path)
}
