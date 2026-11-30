	.globl	_bar
_bar:
	retq
	.comm	___recaulk_impl_foo,4,2
	callq	_foo
