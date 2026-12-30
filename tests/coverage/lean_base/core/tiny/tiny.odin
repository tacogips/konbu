package tiny

@(raven_checked)
inc :: proc(x: u32) -> u32 {
	if x < 100 {
		return x + 1
	}
	return 100
}

@(private)
@(raven_checked)
double_val :: proc(xs: []u8, x: u32) -> u32 {
	n := u32(len(xs))
	if n > 0 {
		return x + x
	}
	return x + 1
}
