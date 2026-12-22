//! Only group permissions survive a restart. Text stays in the agent's memory.
use super::*;
use std::collections::VecDeque;

#[derive(Clone, serde::Serialize, serde::Deserialize)]
pub(super) struct GroupAccess {
    #[serde(flatten)]
    pub group: Destination,
    pub read: bool,
    pub write: bool,
    #[serde(skip, default = "now")]
    since: u64,
    #[serde(skip)]
    messages: VecDeque<Message>,
}

#[derive(Clone, serde::Serialize)]
struct Message {
    #[serde(skip)]
    id: String,
    timestamp: u64,
    from_me: bool,
    text: String,
}

impl GroupAccess {
    pub fn new(group: Destination, read: bool, write: bool) -> Self {
        Self {
            group,
            read,
            write,
            since: now(),
            messages: VecDeque::new(),
        }
    }

    pub fn allows_remote(&self) -> bool {
        self.read && self.write
    }

    pub fn clear(&mut self) {
        self.since = now();
        self.messages.clear();
    }

    pub fn record(&mut self, id: &str, timestamp: u64, from_me: bool, text: &str) {
        if !self.read || timestamp <= self.since || self.messages.iter().any(|m| m.id == id) {
            return;
        }
        if self.messages.len() == 20 {
            self.messages.pop_front();
        }
        self.messages.push_back(Message {
            id: id.into(),
            timestamp,
            from_me,
            text: text.chars().take(512).collect(),
        });
    }
}

pub(super) fn load(service: &str) -> Result<Vec<GroupAccess>, Error> {
    // Replace the same item atomically on first edit so a revoked legacy grant cannot resurface.
    #[derive(serde::Deserialize)]
    #[serde(untagged)]
    enum Saved {
        Groups(Vec<GroupAccess>),
        Legacy(Destination),
    }
    match security_framework::passwords::get_generic_password(service, "destination-v1") {
        Ok(bytes) => match serde_json::from_slice(&bytes)
            .map_err(|_| failure("Saved WhatsApp group access is invalid."))?
        {
            Saved::Groups(groups) => Ok(groups),
            Saved::Legacy(group) => Ok(vec![GroupAccess::new(group, false, true)]),
        },
        Err(e) if e.code() == security_framework_sys::base::errSecItemNotFound => Ok(Vec::new()),
        Err(_) => Err(failure("Could not read WhatsApp settings from Keychain.")),
    }
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Change {
    id: String,
    read: bool,
    write: bool,
    expected_epoch: String,
}

impl Service {
    pub(super) fn set_group_access(&self, body: &[u8]) -> Result<Value, Error> {
        let change: Change = serde_json::from_slice(body)
            .map_err(|_| Error::usage("Choose a group and its read and write permissions."))?;
        let mut status = self.status.lock().unwrap();
        if status.remote_epoch != change.expected_epoch || !status.saved {
            return Err(Error::usage(
                "WhatsApp access changed. Refresh groups and try again.",
            ));
        }
        let mut next = status.group_access.clone();
        let previous = next.iter().find(|g| g.group.id == change.id);
        let granting = (change.read && !previous.is_some_and(|g| g.read))
            || (change.write && !previous.is_some_and(|g| g.write));
        if granting {
            if !status.enabled || status.phase != "connected" {
                return Err(Error::usage(
                    "Connect WhatsApp before granting group access.",
                ));
            }
            let group = self
                .groups
                .iter()
                .find(|g| g.id == change.id)
                .ok_or_else(|| Error::usage("Refresh groups and choose a listed group."))?;
            if previous.is_none() {
                next.push(GroupAccess::new(group.clone(), false, false));
            }
        }
        let entry = next
            .iter_mut()
            .find(|g| g.group.id == change.id)
            .ok_or_else(|| Error::usage("Choose a listed WhatsApp group."))?;
        if let Some(group) = self.groups.iter().find(|g| g.id == change.id) {
            entry.group = group.clone();
        }
        if change.read != entry.read {
            entry.clear();
        }
        entry.read = change.read;
        entry.write = change.write;
        next.retain(|g| g.read || g.write);
        let bytes = serde_json::to_vec(&next)?;
        security_framework::passwords::set_generic_password(
            &self.keychain_service,
            "destination-v1",
            &bytes,
        )
        .map_err(|_| failure("Could not save WhatsApp group access in Keychain."))?;
        status.group_access = next;
        remote::invalidate(&mut status);
        drop(status);
        self.snapshot()
    }
}

pub(super) fn read_messages(status: &Status, body: &[u8]) -> Result<Value, Error> {
    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Read {
        id: String,
        expected_epoch: String,
    }
    let request: Read = serde_json::from_slice(body)
        .map_err(|_| Error::usage("Supply a WhatsApp group and access revision."))?;
    let group = status
        .group_access
        .iter()
        .find(|g| g.group.id == request.id && g.read)
        .filter(|_| {
            status.enabled
                && status.saved
                && status.phase == "connected"
                && status.remote_epoch == request.expected_epoch
        })
        .ok_or_else(|| {
            Error::usage("WhatsApp read access is unavailable. Check Settings → WhatsApp.")
        })?;
    Ok(json!({"messages": group.messages}))
}
