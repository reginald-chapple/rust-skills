# Declarative `macro_rules!` Hygiene, Edition 2024 `:expr` & `proc_macro` Spans

Distilled from **The Rust Reference (`macros-by-example`, `procedural-macros`)**, **The Rust Edition Guide (`macro-fragment-specifiers`)**, and **`RELEASES.md` (`1.88`, `1.91`, `1.99`, `1.100`)**.

## 1. The 5-Point `#[macro_export]` Hygiene Checklist

1. **Qualify every path:** `$crate::__private::helper` for local symbols; `::core::result::Result`, `::core::option::Option`, `::core::convert::From` for standard library items.
2. **Evaluate `:expr` inputs once via `match`:** `match $expr { val => ... }` evaluates `$expr` once *and* keeps temporaries alive across the arm body.
3. **Support trailing commas (`$(,)?`) and `@` private arms:** Prefix internal recursion arms with `@step` (and reject external `@` abuse if needed) instead of exporting helper macros into the crate root!
4. **Never wrap user `$expr` silently inside `unsafe { $expr }` (`clippy::macro_metavars_in_unsafe`):** Bind `let val = $expr;` in **safe** scope *before* entering the macro's internal `unsafe { ... }` block so caller code cannot accidentally execute unchecked unsafe operations!
5. **Edition 2024 `:expr`:** Keep `:expr` (accepts `const { ... }` and `_`) unless overloading a literal `const` token arm (where `:expr_2021` prevents ambiguity).

```rust
//! Shadow-proof `#[macro_export]` hygiene, single-evaluation `match`, and `#[doc(hidden)]` helpers.

/// Internal runtime helpers referenced exclusively by [`bounded_map!`] via `$crate::__private`.
#[doc(hidden)]
pub mod __private {
    pub use std::collections::HashMap;

    /// Pre-allocates a [`HashMap`] with exact capacity without exposing hash details at expansion sites.
    #[must_use]
    pub fn with_exact_cap<K, V>(cap: usize) -> HashMap<K, V> {
        HashMap::with_capacity(cap)
    }
}

/// Constructs a pre-sized `HashMap` evaluating each key/value expression **once** with shadow-proof hygiene.
///
/// Works even when the caller shadows `Result`, `Option`, `Some`, or `HashMap`, and accepts
/// Edition 2024 `const { ... }` expressions natively in `:expr`!
///
/// # Examples
///
/// ```
/// # use tier3_macros_const::bounded_map;
/// // Torture-test hygiene by shadowing stdlib prelude names at the call site:
/// #[expect(dead_code, reason = "intentional prelude shadowing test for macro hygiene")]
/// type Result = ();
/// #[expect(dead_code, reason = "intentional prelude shadowing test for macro hygiene")]
/// struct HashMap;
///
/// let mut calls = 0_u32;
/// let map = bounded_map! {
///     "double_eval_check" => { calls += 1; calls * 10 },
///     "const_expr_2024" => const { 6 * 7 },
/// };
/// assert_eq!(calls, 1); // Evaluated once!
/// assert_eq!(map["double_eval_check"], 10);
/// assert_eq!(map["const_expr_2024"], 42);
/// ```
#[macro_export]
macro_rules! bounded_map {
    // Internal token-counting rule (`@count` avoids per-element reallocations):
    (@count) => { 0_usize };
    (@count $head:tt $($tail:tt)*) => { 1_usize + $crate::bounded_map!(@count $($tail)*) };

    () => {
        $crate::__private::HashMap::new()
    };
    ($($key:expr => $val:expr),+ $(,)?) => {{
        const CAP: usize = $crate::bounded_map!(@count $(($key))+);
        let mut map = $crate::__private::with_exact_cap(CAP);
        $(
            // WHY: `match` evaluates `$key` and `$val` once in safe scope before insertion.
            match ($key, $val) {
                (k, v) => {
                    let _ = map.insert(k, v);
                }
            }
        )+
        map
    }};
}
```

---

## 2. Procedural Macros (`proc_macro`): Span-Preserving Errors & `1.99` `mod foo;`

Procedural macros (`#[proc_macro_derive]`, `#[proc_macro_attribute]`, `#[proc_macro]`) live in a dedicated `proc-macro = true` crate. Follow four production rules:

| Procedural Macro Concern | Anti-Pattern | Production Pattern (Rust `1.88–1.100`) |
| :--- | :--- | :--- |
| **Syntax / attribute errors** | `.unwrap()` / `panic!("bad attr")` | Emit `compile_error!("...")` carrying the offending `TokenTree::span()` so `rust-analyzer` highlights the exact token |
| **Source location inspection** | Parsing `format!("{span:?}")` | Use stabilized `proc_macro::Span::{line, column, start, end, file, local_file}` (`1.88`) |
| **Outlined modules (`1.99`)** | Assuming `#[my_attr] mod m { ... }` always has inline `{ ... }` items | Rust `1.99` stabilized `#[my_attr] mod m;` anywhere inside macro bodies—pass outlined `mod m;` declarations through untouched when no inline items exist |
| **Trait bound inference in `#[derive]`** | Blindly adding `T: MyTrait` for every generic `T` on the struct | Constrain only field types that actually require the bound (or allow `#[my_trait(bound = "...")]`) so `struct Wrapper<T>(PhantomData<T>)` still derives cleanly! |

### Zero-Dependency `TokenStream` `compile_error!` Emission Pattern

Even without `syn`/`quote`, constructing a spanned `compile_error!("...");` takes 10 lines of pure `proc_macro`:

```rust
// Inside a `proc-macro = true` crate:
//
// use proc_macro::{Delimiter, Group, Ident, Literal, Punct, Spacing, Span, TokenStream, TokenTree};
//
// fn spanned_compile_error(span: Span, message: &str) -> TokenStream {
//     let mut msg = Literal::string(message);
//     msg.set_span(span);
//     TokenStream::from_iter([
//         TokenTree::Punct(Punct::new(':', Spacing::Joint)),
//         TokenTree::Punct(Punct::new(':', Spacing::Alone)),
//         TokenTree::Ident(Ident::new("core", span)),
//         TokenTree::Punct(Punct::new(':', Spacing::Joint)),
//         TokenTree::Punct(Punct::new(':', Spacing::Alone)),
//         TokenTree::Ident(Ident::new("compile_error", span)),
//         TokenTree::Punct(Punct::new('!', Spacing::Alone)),
//         TokenTree::Group(Group::new(Delimiter::Parenthesis, TokenStream::from(TokenTree::Literal(msg)))),
//         TokenTree::Punct(Punct::new(';', Spacing::Alone)),
//     ])
// }
```
