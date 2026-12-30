package qmini

State :: struct {
	count: u8,
}

@(raven_checked)
bump :: proc(s: ^State) -> u8 {
	if s.count < 10 {
		s.count += 1
	}
	return s.count
}

@(raven_checked)
reset :: proc(s: ^State) -> u8 {
	s.count = 0
	return s.count
}
