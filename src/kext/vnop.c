/* spec: README.md "The kernel back-fill kext" -- vnode-operation wrappers that a consumer's kext reaches through
   Drydock's `vnodeop wrap OP SYMBOL`: Drydock points the kext's entry for OP at a stub of its own that passes the
   entry's original function as next and jumps here. Each wrapper calls next and amends only what next left out. */
#include <mach/mach_types.h>
#include <sys/types.h>
#include <sys/vnode.h>

#define RK_EXPORT __attribute__((visibility("default"), used))

/* platform: the SDK's sys/vnode.h has no prototype-free name for a getattr vnop's type */
typedef int (*rk_vnop_getattr_t)(struct vnop_getattr_args *);

/* linuxfs finder-copy-fix-design.md, 2026-12-21: macFUSE 5.5.0's _fuse_internal_attr_loadvap sets va_parentid
   for every vnode but the volume root, and 10.9's getattrlist_internal answers an unsupported va_parentid with
   vnode_getparent, which a root lacks, so ATTR_CMN_PAROBJID on a macFUSE root fails EINVAL and a Finder copy
   onto the volume fails -50. A root's parent is 1, as HFS+ reports it and as macFUSE reports the parent of the
   root's children. Every other vnode, every failed call, and every answer next gave is left as it was. */
RK_EXPORT int
recaulk_vnop_getattr_root_parentid(struct vnop_getattr_args *ap, rk_vnop_getattr_t next)
{
	int rc = next(ap);

	if (rc == 0 && VATTR_IS_ACTIVE(ap->a_vap, va_parentid) && !VATTR_IS_SUPPORTED(ap->a_vap, va_parentid) &&
	    vnode_isvroot(ap->a_vp)) {
		VATTR_RETURN(ap->a_vap, va_parentid, 1);
	}
	return rc;
}
