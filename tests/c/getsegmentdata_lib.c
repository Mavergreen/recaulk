/* spec: tests/getsegmentdata-test.sh -- the dylib whose header tests/c/getsegmentdata.c asks about: code in its
   __TEXT, data in its __DATA */
int getsegmentdata_lib_data = 7;
int getsegmentdata_lib_fn(void);
int getsegmentdata_lib_fn(void) { return getsegmentdata_lib_data; }
