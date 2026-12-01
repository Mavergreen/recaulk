/* Initial EVFILT_USER trigger semantics, docs/EVFILT_USER.md. No kernel writes or kext loading here.
   Every wait is bounded. The same cases use kevent and kevent64; receipts' EV_ERROR with data 0 is success. */
#include <sys/event.h>
#include <sys/time.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int failed;
static const struct timespec zero = { 0, 0 }, bound = { 0, 500000000 };
static char cookie;
static void check(int yes, int wide, const char *name) {
 if (!yes) { fprintf(stderr, "FAIL kevent%s %s (errno %d)\n", wide ? "64" : "", name, errno); failed++; }
}
static void set(struct kevent64_s *e, uint64_t id, uint16_t flags, uint32_t ff, int64_t data) {
 memset(e, 0, sizeof *e); e->ident=id; e->filter=EVFILT_USER; e->flags=flags; e->fflags=ff;
 e->data=data; e->udata=(uintptr_t)&cookie;
}
static int call(int wide, int q, const struct kevent64_s *c, int nc, struct kevent64_s *e, int ne,
 const struct timespec *timeout) {
 if (wide) return kevent64(q, c, nc, e, ne, 0, timeout);
 struct kevent in[2], out[2];
 for (int i=0; i<nc; i++) EV_SET(&in[i], (uintptr_t)c[i].ident, c[i].filter, c[i].flags,
  c[i].fflags, (intptr_t)c[i].data, (void *)(uintptr_t)c[i].udata);
 int n=kevent(q, nc ? in : NULL, nc, ne ? out : NULL, ne, timeout);
 for (int i=0; i<n; i++) { memset(&e[i],0,sizeof e[i]); e[i].ident=out[i].ident; e[i].filter=out[i].filter;
  e[i].flags=out[i].flags; e[i].fflags=out[i].fflags; e[i].data=out[i].data; e[i].udata=(uintptr_t)out[i].udata; }
 return n;
}
static void initial(int wide, uint16_t flags) {
 int q=kqueue(); struct kevent64_s c,e; check(q>=0,wide,"create"); if(q<0)return;
 set(&c,17,EV_ADD|flags,NOTE_TRIGGER|NOTE_FFCOPY|0x23,12345);
 check(call(wide,q,&c,1,NULL,0,NULL)==0,wide,"initial change accepted");
 int n=call(wide,q,NULL,0,&e,1,&zero);
 check(n==1,wide,"initial trigger delivered");
 if(n==1) check(e.ident==17 && e.filter==EVFILT_USER && e.data==12345 && e.udata==(uintptr_t)&cookie
  && (e.fflags&NOTE_FFLAGSMASK)==0x23 && (e.flags&(EV_CLEAR|EV_ONESHOT))==flags,wide,"event payload and flags");
 if(flags&EV_ONESHOT) {
  set(&c,17,EV_RECEIPT,NOTE_TRIGGER,0);
  check(call(wide,q,&c,1,&e,1,&zero)==1 && (e.flags&EV_ERROR) && e.data==ENOENT,
   wide,"one-shot removed (ENOENT receipt)");
  set(&c,17,EV_ADD|EV_ONESHOT,NOTE_TRIGGER,99);
  check(call(wide,q,&c,1,NULL,0,NULL)==0 && call(wide,q,NULL,0,&e,1,&zero)==1 && e.data==99,
   wide,"one-shot recreated");
 } else if(flags&EV_CLEAR) check(call(wide,q,NULL,0,&e,1,&zero)==0,wide,"EV_CLEAR drained");
 close(q);
}
static void touch_and_receipts(int wide) {
 int q=kqueue(); struct kevent64_s c,e; check(q>=0,wide,"create"); if(q<0)return;
 set(&c,23,EV_ADD|EV_CLEAR|EV_RECEIPT,0,1);
 check(call(wide,q,&c,1,&e,1,&zero)==1 && (e.flags&EV_ERROR) && e.data==0,wide,"successful receipt");
 check(call(wide,q,NULL,0,&e,1,&zero)==0,wide,"plain ADD stays quiet");
 const uint32_t ff[3]={NOTE_FFCOPY|3,NOTE_FFOR|4,NOTE_FFAND|6};
 const uint32_t want[3]={3,7,6};
 for(int i=0;i<3;i++) {
  set(&c,23,EV_ADD|EV_CLEAR,NOTE_TRIGGER|ff[i],100+i);
  check(call(wide,q,&c,1,NULL,0,NULL)==0,wide,"touch accepted");
  check(call(wide,q,NULL,0,&e,1,&zero)==1 && (e.fflags&NOTE_FFLAGSMASK)==want[i]
   && e.data==100+i && e.udata==(uintptr_t)&cookie,wide,"COPY/OR/AND data and udata");
  check(call(wide,q,NULL,0,&e,1,&zero)==0,wide,"touch clear drained");
 }
 for(int i=0;i<10;i++) { set(&c,23,0,NOTE_TRIGGER,200+i); check(call(wide,q,&c,1,NULL,0,NULL)==0,wide,"burst accepted"); }
 check(call(wide,q,NULL,0,&e,1,&zero)==1 && e.data==209,wide,"burst coalesced with last data");
 check(call(wide,q,NULL,0,&e,1,&zero)==0,wide,"burst drained");
 set(&c,23,EV_DELETE|EV_RECEIPT,0,0);
 check(call(wide,q,&c,1,&e,1,&zero)==1 && (e.flags&EV_ERROR) && e.data==0,wide,"delete receipt");
 check(call(wide,q,&c,1,&e,1,&zero)==1 && (e.flags&EV_ERROR) && e.data==ENOENT,wide,"missing delete receipt");
 set(&c,24,EV_ADD|EV_ONESHOT|EV_RECEIPT,NOTE_TRIGGER,55);
 check(call(wide,q,&c,1,&e,1,&zero)==1 && (e.flags&EV_ERROR) && e.data==0,wide,"trigger add receipt");
 check(call(wide,q,NULL,0,&e,1,&zero)==1 && e.ident==24 && e.data==55,wide,"receipt did not consume trigger");
 set(&c,1,EV_ADD|EV_RECEIPT,0,0); c.filter=-99;
 check(call(wide,q,&c,1,&e,1,&zero)==1 && (e.flags&EV_ERROR) && e.data==EINVAL,wide,"invalid filter receipt");
 close(q); errno=0;
 check(call(wide,-1,NULL,0,&e,1,&zero)==-1 && errno==EBADF,wide,"invalid descriptor");
}
struct wake_args { int wide,q,rc; };
static void *wake(void *p) {
 struct wake_args *a=p; struct kevent64_s c; usleep(20000);
 set(&c,31,EV_ADD|EV_ONESHOT,NOTE_TRIGGER,88);
 a->rc=call(a->wide,a->q,&c,1,NULL,0,NULL); return NULL;
}
static void threaded(int wide) {
 for(int round=0;round<3;round++) {
  int q=kqueue(); pthread_t t; struct wake_args a={wide,q,-1}; struct kevent64_s e;
  check(q>=0,wide,"thread queue"); if(q<0)return;
  int rc=pthread_create(&t,NULL,wake,&a); check(rc==0,wide,"thread create"); if(rc){close(q);return;}
  int n=call(wide,q,NULL,0,&e,1,&bound); pthread_join(t,NULL);
  check(a.rc==0 && n==1 && e.ident==31 && e.data==88,wide,"thread wake before timeout"); close(q);
 }
 /* Identical concurrent wakes may coalesce; require a pending event, never one per sender. */
 int q=kqueue(); pthread_t t[4]; struct wake_args a[4]; struct kevent64_s e; int created=0;
 check(q>=0,wide,"burst queue"); if(q<0)return;
 for(int i=0;i<4;i++) { a[i]=(struct wake_args){wide,q,-1}; if(pthread_create(&t[i],NULL,wake,&a[i]))break; created++; }
 check(created==4,wide,"burst threads created");
 for(int i=0;i<created;i++) {pthread_join(t[i],NULL);check(a[i].rc==0,wide,"concurrent wake accepted");}
 check(call(wide,q,NULL,0,&e,1,&zero)==1 && e.ident==31,wide,"concurrent burst delivered"); close(q);
}
int main(void) {
 for(int wide=0;wide<2;wide++) {
  initial(wide,0); initial(wide,EV_CLEAR); initial(wide,EV_ONESHOT); touch_and_receipts(wide); threaded(wide);
 }
 if(!failed) puts("kfix-user-attach OK (kevent and kevent64)");
 return failed!=0;
}
