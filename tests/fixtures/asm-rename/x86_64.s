	.section	__TEXT,__text,regular,pure_instructions
	.globl	_foo                            ## -- Begin function foo
	.p2align	4
_foo:                                   ## @foo
	.cfi_startproc
	retq
	.cfi_endproc
	.globl	_foobar
_foobar:
	callq	_foo
	movq	_foo@GOTPCREL(%rip), %rax
	leaq	_foo(%rip), %rcx
	callq	"_fdopendir$INODE64"
	jmp	L_foo
	retq
L_foo:
	retq
	.globl	_foo.eh
_foo.eh:
	.quad	_foo # _foo trailing comment
	.section	__TEXT,__cstring,cstring_literals
L_.str:
	.asciz	"_foo"
	.ascii	"_foo"
	.string	"_foo"
## _foo comment
.subsections_via_symbols
