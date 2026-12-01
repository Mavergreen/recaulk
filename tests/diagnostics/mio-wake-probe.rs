use std::time::{Duration,Instant};
fn main(){
 let mut poll=mio::Poll::new().unwrap();
 let waker=mio::Waker::new(poll.registry(),mio::Token(7)).unwrap();
 let thread=std::thread::spawn(move||{std::thread::sleep(Duration::from_millis(50));waker.wake().unwrap();});
 let began=Instant::now();let mut events=mio::Events::with_capacity(4);
 poll.poll(&mut events,Some(Duration::from_millis(500))).unwrap();
 eprintln!("wake events={} elapsed={:?}",events.iter().count(),began.elapsed());thread.join().unwrap();
 assert!(events.iter().any(|e|e.token()==mio::Token(7)),"wake reported success but no wake event arrived");
}
