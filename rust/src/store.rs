//! Where received messages are kept until they are complete.
use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{self, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use crate::core::{CoreEvent, ev};
use crate::types::{Kind, PeerId};

/// Text and data up to this size are kept in memory, everything else that is large goes to a file.
const IN_MEMORY: u64 = 4 << 20;

pub(crate) struct Store {
    downloads: PathBuf,
    incoming: HashMap<(PeerId, u32), Incoming>,
}

impl Store {
    pub fn new(downloads: PathBuf) -> Store {
        Store { downloads, incoming: HashMap::new() }
    }

    /// Keep what an event brings. This runs inside the core, which confirms a message to its sender only if no error
    /// comes out of here. Changes the event: `offset` of a chunk becomes the number of bytes so far, and a complete
    /// message gets its `data` or `file`.
    pub fn take(&mut self, e: &mut CoreEvent) -> io::Result<()> {
        let key = (e.peer, e.transfer);
        match e.what {
            ev::OFFER => {
                let in_memory = matches!(e.kind, Kind::Text | Kind::Data) && e.size <= IN_MEMORY;
                let incoming = if in_memory { Incoming::memory(e.size) } else { Incoming::file(&self.downloads, &e.name)? };
                self.incoming.insert(key, incoming);
            }
            ev::CHUNK => {
                let incoming = self.incoming.get_mut(&key).ok_or(io::ErrorKind::NotFound)?;
                incoming.write(e.offset, &std::mem::take(&mut e.data))?;
                e.offset = incoming.got;
            }
            ev::RECEIVED => {
                let mut incoming = self.incoming.remove(&key).ok_or(io::ErrorKind::NotFound)?;
                e.file = incoming.file.take().map(|(_, path)| path);
                e.data = std::mem::take(&mut incoming.data);
            }
            _ => {}
        }
        Ok(())
    }
    /// The transfer ended early.
    pub fn forget(&mut self, peer: &PeerId, transfer: u32) {
        self.incoming.remove(&(*peer, transfer));
    }
    pub fn clear(&mut self) {
        self.incoming.clear();
    }
}

/// A large message that is arriving. A file that is not finished is deleted when this is dropped.
struct Incoming {
    data: Vec<u8>,
    file: Option<(File, PathBuf)>,
    got: u64,
}

impl Incoming {
    fn memory(size: u64) -> Incoming {
        Incoming { data: vec![0; size as usize], file: None, got: 0 }
    }
    /// A fresh file. Only the extension of the sender's name is kept, because nobody can trust the rest.
    fn file(folder: &Path, name: &str) -> io::Result<Incoming> {
        let mut random = [0; 16];
        getrandom::fill(&mut random).map_err(|e| io::Error::other(e.to_string()))?;
        let mut path = folder.join(PeerId(random).to_string()); // 32 random digits
        let extension: String = Path::new(name)
            .extension()
            .unwrap_or_default()
            .to_string_lossy()
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .take(8)
            .collect();
        path.set_extension(extension);
        Ok(Incoming { data: Vec::new(), file: Some((File::create_new(&path)?, path)), got: 0 })
    }
    fn write(&mut self, offset: u64, chunk: &[u8]) -> io::Result<()> {
        if let Some((file, _)) = &mut self.file {
            file.seek(SeekFrom::Start(offset))?;
            file.write_all(chunk)?;
        } else {
            let place = (offset as usize).checked_add(chunk.len()).and_then(|end| self.data.get_mut(offset as usize..end));
            place.ok_or(io::ErrorKind::InvalidData)?.copy_from_slice(chunk);
        }
        self.got += chunk.len() as u64;
        Ok(())
    }
}

impl Drop for Incoming {
    fn drop(&mut self) {
        if let Some((_, path)) = self.file.take() {
            let _ = fs::remove_file(path);
        }
    }
}

#[cfg(test)]
impl Store {
    /// From now on nothing can be written to the files that are arriving, as on a full disk.
    pub fn break_files(&mut self) {
        for (file, path) in self.incoming.values_mut().filter_map(|i| i.file.as_mut()) {
            *file = File::open(path).unwrap(); // only for reading
        }
    }
}
