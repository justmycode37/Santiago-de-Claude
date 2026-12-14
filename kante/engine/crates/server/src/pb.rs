//! The API's wire types (`kante-api`) and its gRPC service, generated from `kante/proto/kante/v1/engine.proto`
//! (build.rs).
#![allow(clippy::all, clippy::pedantic)]

pub use kante_api::*;

tonic::include_proto!("kante.v1");
