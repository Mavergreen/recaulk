/* spec: electron/content/webkit-order.json -- the total order over the WebKit versions a 10.9 can have, which the
         runtime's loader uses to hold the installed WebKit to its floor. The data states the rule and tests hold this
         to it (tests/electron-webkit-order.sh) */
#ifndef RECAULK_WEBKIT_ORDER_H
#define RECAULK_WEBKIT_ORDER_H

/* UNKNOWN sorts below the rest so that ">= RECAULK_WEBKIT_SAME" refuses it. */
enum recaulk_webkit_order {
    RECAULK_WEBKIT_UNKNOWN = 0,
    RECAULK_WEBKIT_OLDER = 1,
    RECAULK_WEBKIT_SAME = 2,
    RECAULK_WEBKIT_NEWER = 3
};

/* What VERSION is against FLOOR, both a WebKit.framework's CFBundleVersion. UNKNOWN when either is NULL or not of the
   form the data gives, itself against itself included; a caller refuses on it. */
enum recaulk_webkit_order recaulk_webkit_order(const char *version, const char *floor);

#endif
