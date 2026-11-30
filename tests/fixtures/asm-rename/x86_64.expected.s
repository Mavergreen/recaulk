	.section	__TEXT,__text,regular,pure_instructions
	.globl	___recaulk_impl_foo                            ## -- Begin function foo
	.p2align	4
___recaulk_impl_foo:                                   ## @foo
	.cfi_startproc
	retq
	.cfi_endproc
	.globl	_foobar
_foobar:
	callq	___recaulk_impl_foo
	movq	___recaulk_impl_foo@GOTPCREL(%rip), %rax
	leaq	___recaulk_impl_foo(%rip), %rcx
	callq	"___recaulk_impl_fdopendir$INODE64"
	jmp	L_foo
	retq
L_foo:
	retq
	.globl	___recaulk_impl_foo.eh
___recaulk_impl_foo.eh:
	.quad	___recaulk_impl_foo # _foo trailing comment
	.section	__TEXT,__cstring,cstring_literals
L_.str:
	.asciz	"_foo"
	.ascii	"_foo"
	.string	"_foo"
## _foo comment
.subsections_via_symbols
