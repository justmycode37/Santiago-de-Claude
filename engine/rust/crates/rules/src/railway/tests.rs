use super::*;
use base64::{engine::general_purpose::STANDARD,Engine};
fn data(name:&str)->String{
    STANDARD.encode(std::fs::read(format!("../../../../apps/ios/Santiago/Resources/Data/Map/{name}.bin")).unwrap())
}
fn fixture(name:&str)->Value{
    serde_json::from_slice(&std::fs::read(format!("../../../../apps/ios/SantiagoTests/Fixtures/{name}.json")).unwrap()).unwrap()
}
fn world()->&'static Graph{
    static GRAPH:LazyLock<Graph>=LazyLock::new(||Graph::load(vec![data("rails")]).unwrap());
    &GRAPH
}
#[test]
fn swiss_routes_preserve_distance_and_stay_on_tracks(){
    let g=world();
    let routes=fixture("track-ways");
    assert!(routes.as_array().unwrap().len()>=35);
    for w in routes.as_array().unwrap(){
        let line=Line::measured(crate::geo::decode(w["path"].as_str().unwrap()).iter().map(|p|Point(p.lon,p.lat)).collect());
        let mode=w["mode"].as_i64().unwrap() as i32;
        let matched=g.match_line(&line,mode,None).unwrap_or_else(||panic!("{}",w["name"]));
        assert!((matched.len()-line.len()).abs()<0.01);
        assert!(matched.cum.windows(2).all(|d|d[1]>d[0]),"{}",w["name"]);
        let actual=Line::measured(matched.pts);
        let mut off=0;let mut n=0;let mut d=0.;
        while d<actual.len()-0.005{
            let a=actual.at(d);let dir=a.local(actual.at(d+0.005)).unit();
            if !g.near(a,1.6).iter().any(|p|p.toward.dot(dir).abs()>0.985){off+=1}
            n+=1;d+=0.005f64.max(actual.len()/800.);
        }
        assert!(off*50<=n,"{} {off}/{n}",w["name"]);
    }
}
#[test]
fn bern_platforms_join_across_switches(){
    let g=world();let f=fixture("bern-rides");
    let platforms=Platforms::load(data("platform-tracks"),Some(g.count()),Some(g.ids.len())).unwrap();
    for p in [&Platforms::default(),&platforms]{
        let mut session=Session::default();
        let mut joined=0;
        for r in f["rides"].as_array().unwrap(){
            let way=|k:&str|r[k]["path"].as_u64().map(|i|json!({"text":f["ways"][i as usize],"start":r[k]["start"],"end":r[k]["end"]}));
            let stop=|k:&str|Point(r[k][1].as_f64().unwrap(),r[k][0].as_f64().unwrap());
            let standing=stop("from")==stop("to");
            let v:Vehicle=serde_json::from_value(json!({"mode":1,"from":stop("from"),"to":stop("to"),"standing":standing,"behind":way("behind"),"way":way("way"),"onward":way("onward")})).unwrap();
            let out=session.vehicle(g,p,&v,1);
            let mut meet=|a:Option<&ways::Laid>,b:Option<&ways::Laid>,k:&str,j:&str|{
                if let (Some(a),Some(b))=(a,b){
                    if r[k]["end"]==1 && r[j]["start"]==0 {
                        let gap=a.line.pts.last().unwrap().distance(b.line.pts[0]);
                        assert!(gap<0.5,"{} gap {gap}",r["name"]);joined+=1;
                    }
                }
            };
            if standing{meet(out.behind.as_ref(),out.onward.as_ref(),"behind","onward")}
            else{meet(out.behind.as_ref(),out.way.as_ref(),"behind","way");meet(out.way.as_ref(),out.onward.as_ref(),"way","onward")}
        }
        assert!(joined>100,"{joined}");
    }
}
