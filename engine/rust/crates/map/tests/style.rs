//! Every style the apps have is one the engine can read: an expression it does not know fails here, not on a phone.
#[test]
fn it_reads_every_style_of_the_apps() {
    let all = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Data/Map");
    for (name, least) in [("ground-light", 60), ("ground-dark", 50), ("ground-satellite", 5)] {
        let json = std::fs::read_to_string(format!("{all}/{name}.json")).unwrap();
        let style = kante_map::Style::read(&json).unwrap_or_else(|e| panic!("{name}: {e:?}"));
        assert!(style.layers.len() >= least, "{name}: {}", style.layers.len());
    }
}
