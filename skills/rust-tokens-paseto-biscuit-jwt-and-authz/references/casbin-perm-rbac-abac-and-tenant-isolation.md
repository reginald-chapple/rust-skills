# Multi-Tenant Authorization: `casbin-rs` `PERM`, Deny-Override RBAC & Object-Level ABAC

Distilled from **Apache `casbin-rs` (`PERM` Metamodel)** and **OWASP Authorization / BOLA Cheat Sheets**.

## 1. Production Multi-Tenant `casbin-rs` `PERM` Model (RBAC with Domains + Deny-Override)

Never deploy a flat global `admin` role in a multi-tenant SaaS where `alice` being an `admin` in `tenant_a` accidentally grants access to `tenant_b`! Use **`casbin-rs` RBAC with Domains + Deny-Override**:

```ini
# rbac_with_domains_and_deny.conf
[request_definition]
r = sub, dom, obj, act

[policy_definition]
p = sub, dom, obj, act, eft

[role_definition]
# `g(user, role, tenant_domain)` scopes every role assignment to an explicit tenant!
g = _, _, _

[policy_effect]
# Deny-override: at least one `allow` MUST match AND ZERO `deny` rules may match!
e = some(where (p.eft == allow)) && !some(where (p.eft == deny))

[matchers]
m = g(r.sub, p.sub, r.dom) && r.dom == p.dom && keyMatch2(r.obj, p.obj) && r.act == p.act
```

### Lock-Free Concurrent `casbin::Enforcer` Sharing (`ArcSwap` Snapshot Pattern)

`casbin::Enforcer` is **`!Sync`** (internal role-graph caches are non-atomic). Wrapping it in `tokio::sync::Mutex<Enforcer>` turns authorization into a single-threaded bottleneck, and even `RwLock` suffers cache-line bouncing at high QPS:
- **Canonical High-Throughput Pattern:** Wrap an immutable `Enforcer` in **`arc_swap::ArcSwap<Enforcer>`** (note: `CoreApi::enforce(&self, ...)` takes **`&self`**, so once wrapped in a read-only `Sync` wrapper or thread-local clone per worker, or `tokio::sync::RwLock<CachedEnforcer>` for moderate QPS where `enforce(&self)` acquires only a shared `.read().await` lock!). When an admin updates policies in PostgreSQL (`sqlx-adapter`), build a brand-new `Enforcer` off-lock and atomically swap the pointer!

---

## 2. Eliminating BOLA / IDOR: Pair Policy Checks with Tenant-Scoped SQL + ABAC Ownership

Passing Casbin's `(alice, tenant_a, "/invoices", "read")` proves functional permission in `tenant_a`, **not** that `invoice_id = 999` belongs to `tenant_a`!
1. **Always bind `tenant_id` directly in SQL:** `SELECT ... FROM invoices WHERE tenant_id = $1 AND invoice_id = $2` (never `WHERE invoice_id = $1` followed by an easy-to-forget `if` check!).
2. **Enforce Default-Deny + Deny-Override + Resource-Owner ABAC** in a pure, deterministic policy module testable without HTTP or DB setup:

```rust
//! Pure-Rust multi-tenant RBAC + Deny-Override + ABAC resource-ownership policy engine.

use std::collections::{BTreeMap, BTreeSet};

/// Explicit rule effect (`Deny` always overrides `Allow`!).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyEffect {
    /// Grants access unless overridden by a matching [`Self::Deny`].
    Allow,
    /// Explicitly blocks access even when another role grants [`Self::Allow`].
    Deny,
}

/// Multi-tenant `(role, tenant_id, resource_kind, action) -> effect` rule (`casbin` `p` tuple).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TenantPolicyRule {
    /// Role or subject identifier.
    pub role: String,
    /// Tenant / organization domain (`dom`).
    pub tenant_id: String,
    /// Target resource type (e.g., `"invoice"`).
    pub resource_kind: String,
    /// Operation (`"read"`, `"approve"`, `"delete"`).
    pub action: String,
    /// Allow or Deny effect.
    pub effect: PolicyEffect,
}

/// Resource metadata evaluated by ABAC object-level ownership & tenant-isolation guards.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProtectedResource<'a> {
    /// Resource type (`"invoice"`).
    pub kind: &'a str,
    /// Owning tenant (`MUST` match caller's active tenant context!).
    pub tenant_id: &'a str,
    /// Creator / owner subject ID (used for Separation-of-Duties & self-service ABAC).
    pub owner_sub: &'a str,
}

/// Deterministic, `Send + Sync` immutable authorization snapshot (safe to share lock-free via `Arc`!).
#[derive(Debug, Default, Clone)]
pub struct TenantAuthorizer {
    /// Maps `(subject, tenant_id) -> Set<role>` (`casbin` `g(sub, role, dom)`).
    role_bindings: BTreeMap<(String, String), BTreeSet<String>>,
    /// Immutable policy table evaluated with default-deny + deny-override semantics.
    rules: Vec<TenantPolicyRule>,
}

impl TenantAuthorizer {
    /// Assigns `role` to `subject` strictly within `tenant_id` (zero cross-tenant privilege bleed!).
    pub fn grant_tenant_role(&mut self, subject: &str, tenant_id: &str, role: &str) {
        self.role_bindings
            .entry((String::from(subject), String::from(tenant_id)))
            .or_default()
            .insert(String::from(role));
    }

    /// Appends a [`TenantPolicyRule`] to the snapshot.
    pub fn add_rule(&mut self, rule: TenantPolicyRule) {
        self.rules.push(rule);
    }

    /// Evaluates **Tenant Isolation + RBAC with Domains + Deny-Override + Separation-of-Duties ABAC**.
    ///
    /// - Fails closed (`false`) if `active_tenant != resource.tenant_id` (blocks BOLA/IDOR!).
    /// - Fails closed (`false`) on `"approve"` when `subject == resource.owner_sub` (ABAC Separation of Duties!).
    /// - Requires `>= 1` matching [`PolicyEffect::Allow`] and `0` matching [`PolicyEffect::Deny`].
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier5_tokens_authz_demo::{PolicyEffect, ProtectedResource, TenantAuthorizer, TenantPolicyRule};
    /// let mut authz = TenantAuthorizer::default();
    /// authz.grant_tenant_role("alice", "tenant_a", "finance_approver");
    /// authz.add_rule(TenantPolicyRule {
    ///     role: String::from("finance_approver"),
    ///     tenant_id: String::from("tenant_a"),
    ///     resource_kind: String::from("invoice"),
    ///     action: String::from("approve"),
    ///     effect: PolicyEffect::Allow,
    /// });
    ///
    /// let bob_invoice = ProtectedResource { kind: "invoice", tenant_id: "tenant_a", owner_sub: "bob" };
    /// assert!(authz.is_authorized("alice", "tenant_a", &bob_invoice, "approve"));
    ///
    /// // 1. ABAC Separation of Duties: Alice CANNOT approve her OWN invoice!
    /// let alice_own = ProtectedResource { kind: "invoice", tenant_id: "tenant_a", owner_sub: "alice" };
    /// assert!(!authz.is_authorized("alice", "tenant_a", &alice_own, "approve"));
    ///
    /// // 2. Tenant Isolation (BOLA defense): Alice's `tenant_a` role grants ZERO access in `tenant_b`!
    /// let other_tenant = ProtectedResource { kind: "invoice", tenant_id: "tenant_b", owner_sub: "bob" };
    /// assert!(!authz.is_authorized("alice", "tenant_a", &other_tenant, "approve"));
    ///
    /// // 3. Deny-Override: suspending `"finance_approver"` or adding an explicit `Deny` blocks immediately!
    /// authz.add_rule(TenantPolicyRule {
    ///     role: String::from("finance_approver"),
    ///     tenant_id: String::from("tenant_a"),
    ///     resource_kind: String::from("invoice"),
    ///     action: String::from("approve"),
    ///     effect: PolicyEffect::Deny,
    /// });
    /// assert!(!authz.is_authorized("alice", "tenant_a", &bob_invoice, "approve"));
    /// ```
    #[must_use]
    pub fn is_authorized(
        &self,
        subject: &str,
        active_tenant: &str,
        resource: &ProtectedResource<'_>,
        action: &str,
    ) -> bool {
        // Hard ABAC Firewall 1: Strict multi-tenant object isolation (prevents cross-tenant IDOR)
        if active_tenant != resource.tenant_id {
            return false;
        }
        // Hard ABAC Firewall 2: Separation of Duties on financial/privileged approvals
        if action == "approve" && subject == resource.owner_sub {
            return false;
        }

        let Some(roles) = self
            .role_bindings
            .get(&(String::from(subject), String::from(active_tenant)))
        else {
            return false; // Default-deny when subject holds no roles in `active_tenant`
        };

        let mut saw_allow = false;
        for rule in &self.rules {
            if rule.tenant_id == active_tenant
                && rule.resource_kind == resource.kind
                && rule.action == action
                && roles.contains(&rule.role)
            {
                match rule.effect {
                    PolicyEffect::Deny => return false, // Deny-override short-circuits immediately!
                    PolicyEffect::Allow => saw_allow = true,
                }
            }
        }
        saw_allow
    }
}
```
