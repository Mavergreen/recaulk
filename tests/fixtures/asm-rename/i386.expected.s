	.section	__TEXT,__text,regular,pure_instructions
	.globl	_bar
_bar:
	calll	___recaulk_impl_foo
	movl	L_foo$non_lazy_ptr, %eax
	movl	$___recaulk_impl_foo, %ecx
	leal	___recaulk_impl_foo-L2$pb(%ecx), %ecx
	retl
	.section	__IMPORT,__pointers,non_lazy_symbol_pointers
L_foo$non_lazy_ptr:
	.indirect_symbol	___recaulk_impl_foo
	.long	0
.subsections_via_symbols
