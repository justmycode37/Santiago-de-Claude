//! Leaves out the numbers of a request that are no numbers.

use crate::pb;

pub trait Finite {
    fn finite(&mut self) {}
}
fn finite(v: &mut Option<f32>) {
    if v.is_some_and(|v| !v.is_finite()) {
        *v = None;
    }
}
impl<T: Finite> Finite for Option<T> {
    fn finite(&mut self) {
        if let Some(t) = self {
            t.finite();
        }
    }
}
macro_rules! impl_finite {
    (none: $($t:ident),*) => { $(impl Finite for pb::$t {})* };
    ($($t:ident { $(f: [$($f:ident),*])? $(n: [$($n:ident),*])? })*) => {
        $(impl Finite for pb::$t {
            fn finite(&mut self) {
                $($(finite(&mut self.$f);)*)?
                $($(self.$n.finite();)*)?
            }
        })*
    };
}
impl_finite!(
    none: MetaRequest, SearchRequest, ReverseRequest, DeparturesRequest, TripRequest,
    FormationRequest, VehiclesRequest, MatchRequest, RefreshRequest
);
impl_finite! {
    PlanOptions { f: [walk_speed, max_walk_min] }
    PlaceRef { f: [heading] }
    WalkRequest { f: [limit_s] n: [from, to, options] }
    ReachRequest { n: [from, options] }
    DueRequest { f: [radius] }
    IdentifyRequest { f: [bearing, radius] }
    AroundRequest { f: [heading] }
    PositionFix { f: [speed, course] }
}
impl Finite for pb::AboardRequest {
    fn finite(&mut self) {
        self.fixes.iter_mut().for_each(Finite::finite);
    }
}
impl Finite for pb::PlanRequest {
    fn finite(&mut self) {
        if let Some(pb::plan_request::Start::From(f)) = &mut self.start {
            f.finite();
        }
        self.to.finite();
        for v in &mut self.via {
            v.place.finite();
        }
        self.options.finite();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire;

    #[test]
    fn every_float_a_request_can_carry_is_made_finite() {
        use prost::Message;
        use prost_types::{field_descriptor_proto::Type, DescriptorProto};
        use std::collections::HashMap;

        let options = pb::PlanOptions {
            walk_speed: Some(f32::INFINITY),
            max_walk_min: Some(f32::NAN),
            transfer_margin_s: Some(60),
            ..Default::default()
        };
        let pl = pb::PlaceRef { id: Some("st:1".into()), heading: Some(f32::NAN), ..Default::default() };
        let mut r = pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(pl.clone())),
            to: Some(pl),
            options: Some(options),
            ..Default::default()
        };
        r.finite();
        let (opt, d) = (wire::options(r.options.as_ref()), wire::PlanOptions::default());
        assert_eq!((opt.walk_speed, opt.max_walk_min, opt.transfer_margin_s), (d.walk_speed, d.max_walk_min, 60));
        let from_h = match &r.start {
            Some(pb::plan_request::Start::From(f)) => f.heading,
            _ => None,
        };
        assert_eq!((from_h, r.to.unwrap().heading), (None, None));
        let mut due = pb::DueRequest { radius: Some(f32::NEG_INFINITY), ..Default::default() };
        due.finite();
        assert_eq!(due.radius, None);

        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../proto");
        let fds = protox::compile([root.join("kante/v1/engine.proto")], [&root]).unwrap();
        let file = fds.file.iter().find(|f| f.name() == "kante/v1/engine.proto").unwrap();
        fn index<'a>(prefix: &str, ms: &'a [DescriptorProto], out: &mut HashMap<String, &'a DescriptorProto>) {
            for m in ms {
                let name = format!("{prefix}.{}", m.name());
                index(&name, &m.nested_type, out);
                out.insert(name, m);
            }
        }
        let mut messages = HashMap::new();
        index(&format!(".{}", file.package()), &file.message_type, &mut messages);

        type Path = Vec<(u32, Type, String)>;
        fn floats(
            messages: &HashMap<String, &DescriptorProto>,
            name: &str,
            way: &mut Path,
            seen: &mut Vec<String>,
            out: &mut Vec<Path>,
        ) {
            seen.push(name.to_string());
            for f in &messages[name].field {
                way.push((f.number() as u32, f.r#type(), f.name().to_string()));
                match f.r#type() {
                    Type::Float | Type::Double => out.push(way.clone()),
                    Type::Message if !seen.iter().any(|s| s == f.type_name()) => {
                        floats(messages, f.type_name(), way, seen, out)
                    }
                    _ => {}
                }
                way.pop();
            }
            seen.pop();
        }
        fn varint(mut v: u64, out: &mut Vec<u8>) {
            while v >= 0x80 {
                out.push(v as u8 | 0x80);
                v >>= 7;
            }
            out.push(v as u8);
        }
        fn nan_request(path: &Path) -> (Vec<u8>, Vec<u8>) {
            let (n, ty, _) = path.last().unwrap();
            let nan =
                if *ty == Type::Float { f32::NAN.to_le_bytes().to_vec() } else { f64::NAN.to_le_bytes().to_vec() };
            let mut bytes = Vec::new();
            varint(u64::from(n << 3 | if *ty == Type::Float { 5 } else { 1 }), &mut bytes);
            bytes.extend(&nan);
            for (n, _, _) in path.iter().rev().skip(1) {
                let mut outer = Vec::new();
                varint(u64::from(n << 3 | 2), &mut outer);
                varint(bytes.len() as u64, &mut outer);
                outer.extend(bytes);
                bytes = outer;
            }
            (bytes, nan)
        }
        fn decoded<M: Message + Default + Finite>(bytes: &[u8]) -> Vec<u8> {
            let mut m = M::decode(bytes).unwrap();
            m.finite();
            m.encode_to_vec()
        }
        type Decode = fn(&[u8]) -> Vec<u8>;
        macro_rules! decoders { ($($t:ident),*) => { HashMap::<&str, Decode>::from([$((stringify!($t), decoded::<pb::$t> as Decode)),*]) }; }
        let by_type = decoders!(
            MetaRequest,
            SearchRequest,
            ReverseRequest,
            PlanRequest,
            WalkRequest,
            ReachRequest,
            DeparturesRequest,
            TripRequest,
            FormationRequest,
            VehiclesRequest,
            DueRequest,
            IdentifyRequest,
            MatchRequest,
            AroundRequest,
            AboardRequest,
            RefreshRequest
        );
        let mut checked = 0;
        for method in file.service.iter().flat_map(|s| &s.method) {
            let input = method.input_type();
            let short = input.rsplit('.').next().unwrap();
            let decode = by_type
                .get(short)
                .unwrap_or_else(|| panic!("{}'s request {short}: add it to this test", method.name()));
            let mut paths = Vec::new();
            floats(&messages, input, &mut Vec::new(), &mut Vec::new(), &mut paths);
            for path in paths {
                let (bytes, nan) = nan_request(&path);
                assert!(
                    !decode(&bytes).windows(nan.len()).any(|w| w == nan),
                    "{short}.{}",
                    path.iter().map(|p| p.2.as_str()).collect::<Vec<_>>().join(".")
                );
                checked += 1;
            }
        }
        assert!(checked >= 15, "only {checked} floats found in the requests");
    }
}
