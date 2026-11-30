	.section	__TEXT,__text,regular,pure_instructions
	.globl	_bar
_bar:
	calll	_foo
	movl	L_foo$non_lazy_ptr, %eax
	movl	$_foo, %ecx
	leal	_foo-L2$pb(%ecx), %ecx
	retl
	.section	__IMPORT,__pointers,non_lazy_symbol_pointers
L_foo$non_lazy_ptr:
	.indirect_symbol	_foo
	.long	0
.subsections_via_symbols
