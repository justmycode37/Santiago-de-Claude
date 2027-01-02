//! What tools/shared.mts makes the three clients' files from. Rust is the only source of application wire types and of what an app needs before it has the rules.
fn main() {
    println!(r#"{{"schema":{},"startup":{}}}"#, kante_rules::application_schema(), kante_rules::startup_policy());
}
