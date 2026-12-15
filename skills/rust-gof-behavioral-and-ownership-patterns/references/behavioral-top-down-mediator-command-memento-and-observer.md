# Ownership Choreography: Top-Down `Mediator`, Undoable `Command`, `Memento` & `Observer`

Modernized to **Rust Edition 2024 (`rustc 1.100.1`)** from **Fadeev's *Design Patterns in Rust* (`behavioral/{mediator,command,memento,observer}`)**, eliminating `Rc<RefCell>` panic traps, `&String` signatures, and zero-subscriber `.unwrap()` panics.

## 1. Ownership Choreography Matrix

| Pattern | Classic OOP Borrow Trap | Idiomatic Rust 2024 Solution |
| :--- | :--- | :--- |
| **Mediator** | Mutual mutable refs (`Comp <-> Mediator`) cause `BorrowMutError` & `Rc` cycles | **Top-Down Ownership:** Mediator owns `HashMap<String, Box<dyn Comp>>`, splits external API from `&mut dyn Mediator`, and leases (`remove` → call → `insert`) |
| **Command** | Storing `&mut Receiver` inside queued commands violates aliasing | Pass `ctx: &mut AppContext` top-down into `execute`/`undo`; store backup delta on the command in `Vec<Box<dyn Command>>` |
| **Memento** | Exposing internal fields breaks encapsulation | Private-field `Snapshot` struct (same-module access) or `serde` `Serialize`/`Deserialize` for persistence |
| **Observer** | Raw `fn` pointers block capturing closures; `.unwrap()` panics on empty topics | `SubscriptionId` handle + `Box<dyn FnMut(&Payload)>` (or `tokio::sync::broadcast` for async tasks) |

---

## 2. Top-Down Ownership `Mediator` (Zero `Rc<RefCell>`)

Control always flows top-down from `main()` into `TrainStation`'s **external API** (`accept`, `depart`). During callbacks, the station temporarily **removes** the next train from its `HashMap`, passes `&mut dyn Mediator` (`self`) into `arrive`, and re-inserts it—100% compile-time borrow-checked:

```rust
//! Top-Down Ownership `Mediator` using a compile-time-checked component lease (zero `RefCell`).

use std::collections::{HashMap, VecDeque};

/// Internal callback interface exposed *only* to components during an active event.
pub trait Mediator {
    /// Requests platform access; returns `true` if granted immediately or `false` if queued.
    fn notify_arrival(&mut self, train_name: &str) -> bool;
    /// Releases the platform and dispatches the next queued train, if any.
    fn notify_departure(&mut self, train_name: &str);
}

/// Collaborating component: holds **no** pointer to the mediator!
pub trait Train {
    /// Stable identifier (idiomatic `&str`, never `&String`).
    fn name(&self) -> &str;
    /// Invoked when the train attempts to enter the platform.
    fn arrive(&mut self, mediator: &mut dyn Mediator);
    /// Invoked when the train leaves the platform.
    fn depart(&mut self, mediator: &mut dyn Mediator);
}

/// Concrete train tracking whether it is currently parked on the platform.
pub struct ExpressTrain {
    name: String,
    on_platform: bool,
}

impl ExpressTrain {
    /// Creates a new named train.
    #[must_use]
    pub fn new(name: impl Into<String>) -> Self {
        Self { name: name.into(), on_platform: false }
    }
}

impl Train for ExpressTrain {
    fn name(&self) -> &str { &self.name }

    fn arrive(&mut self, mediator: &mut dyn Mediator) {
        self.on_platform = mediator.notify_arrival(&self.name);
    }

    fn depart(&mut self, mediator: &mut dyn Mediator) {
        self.on_platform = false;
        mediator.notify_departure(&self.name);
    }
}

/// Top-down owner & mediator coordinating platform access without `Rc<RefCell>`.
#[derive(Default)]
pub struct TrainStation {
    trains: HashMap<String, Box<dyn Train>>,
    queue: VecDeque<String>,
    on_platform: Option<String>,
}

impl TrainStation {
    /// External API: takes ownership of `train` and triggers its arrival workflow.
    pub fn accept(&mut self, mut train: impl Train + 'static) {
        let key = train.name().to_owned();
        if self.trains.contains_key(&key) {
            return;
        }
        train.arrive(self);
        self.trains.insert(key, Box::new(train));
    }

    /// External API: removes `name` from the station and triggers departure coordination.
    pub fn depart(&mut self, name: &str) -> bool {
        if let Some(mut train) = self.trains.remove(name) {
            train.depart(self);
            true
        } else {
            false
        }
    }

    /// Name of the train currently occupying the platform, if any.
    #[must_use]
    pub fn current_platform_train(&self) -> Option<&str> {
        self.on_platform.as_deref()
    }
}

impl Mediator for TrainStation {
    fn notify_arrival(&mut self, train_name: &str) -> bool {
        if self.on_platform.is_some() {
            self.queue.push_back(train_name.to_owned());
            false
        } else {
            self.on_platform = Some(train_name.to_owned());
            true
        }
    }

    fn notify_departure(&mut self, train_name: &str) {
        if self.on_platform.as_deref() != Some(train_name) {
            return;
        }
        self.on_platform = None;
        if let Some(next_name) = self.queue.pop_front() {
            // WHY: Temporarily leasing (`remove` -> `arrive(self)` -> `insert`) satisfies
            // `&mut self` aliasing rules at compile time with zero `RefCell` overhead!
            if let Some(mut next_train) = self.trains.remove(&next_name) {
                next_train.arrive(self);
                self.trains.insert(next_name, next_train);
            }
        }
    }
}
```

---

## 3. Top-Down Context `Command` + Undo History & Opaque `Memento`

Commands receive `&mut Document` at execution time instead of holding mutable references, while `DocumentSnapshot` keeps its payload private so external history caretakers cannot tamper with saved state:

```rust
//! Top-down context `Command` undo stack paired with an opaque `Memento` snapshot.

/// Mutable receiver passed top-down into commands.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Document {
    text: String,
}

/// **Memento**: opaque snapshot whose private field preserves [`Document`] encapsulation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DocumentSnapshot {
    text: String,
}

impl Document {
    /// Current document text.
    #[must_use]
    pub fn text(&self) -> &str { &self.text }

    /// Captures an opaque [`DocumentSnapshot`].
    #[must_use]
    pub fn save(&self) -> DocumentSnapshot {
        DocumentSnapshot { text: self.text.clone() }
    }

    /// Restores document state from a prior [`DocumentSnapshot`].
    pub fn restore(&mut self, snapshot: DocumentSnapshot) {
        self.text = snapshot.text;
    }
}

/// Undoable **Command** operating on a top-down `&mut Document` context.
pub trait Command {
    /// Executes the command; returns `true` if it mutated state and should be pushed to undo history.
    fn execute(&mut self, doc: &mut Document) -> bool;
    /// Reverts the command's prior mutation.
    fn undo(&mut self, doc: &mut Document);
}

/// Appends text to a [`Document`] and stores a [`DocumentSnapshot`] for exact undo.
pub struct AppendCommand {
    addition: String,
    backup: Option<DocumentSnapshot>,
}

impl AppendCommand {
    /// Creates an append command for `addition`.
    #[must_use]
    pub fn new(addition: impl Into<String>) -> Self {
        Self { addition: addition.into(), backup: None }
    }
}

impl Command for AppendCommand {
    fn execute(&mut self, doc: &mut Document) -> bool {
        self.backup = Some(doc.save());
        doc.text.push_str(&self.addition);
        true
    }

    fn undo(&mut self, doc: &mut Document) {
        if let Some(snapshot) = self.backup.take() {
            doc.restore(snapshot);
        }
    }
}

/// Editor coordinator owning the [`Document`] and heterogeneous undo stack.
#[derive(Default)]
pub struct EditorSession {
    doc: Document,
    history: Vec<Box<dyn Command>>,
}

impl EditorSession {
    /// Runs `cmd` and pushes it onto undo history if it modified the document.
    pub fn run(&mut self, mut cmd: impl Command + 'static) {
        if cmd.execute(&mut self.doc) {
            self.history.push(Box::new(cmd));
        }
    }

    /// Undoes the most recent mutating command.
    pub fn undo(&mut self) -> bool {
        if let Some(mut cmd) = self.history.pop() {
            cmd.undo(&mut self.doc);
            true
        } else {
            false
        }
    }

    /// Current document text.
    #[must_use]
    pub fn text(&self) -> &str { self.doc.text() }
}
```

---

## 4. `SubscriptionId`-Keyed `FnMut` `Observer` Hub (Panic-Free)

Unlike raw `fn(String)` subscribers (which cannot capture state), returning an opaque `SubscriptionId` lets **capturing `FnMut` closures** subscribe and deterministically `unsubscribe`, while `notify` safely handles topics with zero listeners:

```rust
//! Handle-keyed `Observer` supporting stateful `FnMut` closures and panic-free dispatch.

use std::collections::HashMap;

/// Typed event topics.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum EditorEvent {
    /// File loaded from disk.
    Load,
    /// File saved to disk.
    Save,
}

/// Opaque handle returned by [`EventHub::subscribe`] for deterministic removal.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct SubscriptionId(u64);

type Listener = Box<dyn FnMut(&str)>;

/// Synchronous in-process **Observer** hub.
#[derive(Default)]
pub struct EventHub {
    next_id: u64,
    listeners: HashMap<EditorEvent, Vec<(SubscriptionId, Listener)>>,
}

impl EventHub {
    /// Registers a stateful listener for `topic` and returns its [`SubscriptionId`].
    pub fn subscribe(
        &mut self,
        topic: EditorEvent,
        listener: impl FnMut(&str) + 'static,
    ) -> SubscriptionId {
        let id = SubscriptionId(self.next_id);
        self.next_id = self.next_id.saturating_add(1);
        self.listeners.entry(topic).or_default().push((id, Box::new(listener)));
        id
    }

    /// Removes the listener identified by `id` (no-op if already removed or topic unused).
    pub fn unsubscribe(&mut self, topic: EditorEvent, id: SubscriptionId) -> bool {
        let Some(entries) = self.listeners.get_mut(&topic) else {
            return false;
        };
        let before = entries.len();
        entries.retain(|(entry_id, _)| *entry_id != id);
        entries.len() != before
    }

    /// Dispatches `payload` to all active listeners for `topic` without panicking on empty topics.
    pub fn notify(&mut self, topic: EditorEvent, payload: &str) {
        if let Some(entries) = self.listeners.get_mut(&topic) {
            for (_, listener) in entries.iter_mut() {
                listener(payload);
            }
        }
    }
}
```
