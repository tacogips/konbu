// Half-open parts in physical key coordinates, including voicing keys.
package partition

Part :: struct { start, stop: u16 }

@(private)
part_fits :: proc (cursor, start, stop, limit: u16) -> bool {
	return start == cursor && start < stop && stop <= limit
}

complete :: proc(parts: []Part, limit: u16) -> bool {
	if u64(len(parts)) > u64(limit) do return false
	cursor: u16 = 0
	count := u32(len(parts))
	for i in u32(0) ..< count {
		part := parts[i]
		if !part_fits(cursor, part.start, part.stop, limit) do return false
		cursor = part.stop
	}
	return cursor == limit
}
