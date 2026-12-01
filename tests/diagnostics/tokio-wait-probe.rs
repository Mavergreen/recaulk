use std::time::{Duration,Instant};
fn main(){
 let mode=std::env::args().nth(1).unwrap();
 let rt=tokio::runtime::Builder::new_multi_thread().enable_all().build().unwrap();
 let began=Instant::now();eprintln!("{mode}: runtime ready");
 rt.block_on(async{
  if mode.contains("read") {let _=tokio::fs::read("/etc/hosts").await.unwrap();eprintln!("{mode}: file read returned");}
  if mode.contains("timer") {tokio::time::sleep(Duration::from_millis(50)).await;eprintln!("{mode}: timer returned");}
 });eprintln!("{mode}: finished {:?}",began.elapsed());
}
