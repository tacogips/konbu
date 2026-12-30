#+build darwin
package konbu_app

import "core:fmt"
import "core:strings"
import "konbu:model"
import zenz_metal "konbu:model/zenz/metal"
import "konbu:settings"
import "konbu:worker"

// Host adapter resolver injected into `imk.Session_Table` (design 3 & 8.1).
// Concrete model adapters are bound only in `app/konbu`, keeping `imk`, `worker`,
// and `engine` free of concrete model family imports.
resolve_model_config :: proc(
	user: rawptr,
	choice: settings.Model_Choice,
	models_dir: string,
	dir_buf: []u8,
) -> (cfg: worker.Model_Config, display_name: string) {
	_ = user
	switch choice {
	case .None:
		return worker.Model_Config{}, ""
	case .Zenz_V3_5_XSmall:
		name := settings.model_name(choice)
		dir := format_model_dir(models_dir, name, dir_buf)
		return worker.Model_Config{
			adapter = zenz_metal.adapter(),
			dir     = dir,
		}, name
	case .Nagamochi_V1_Stage2:
		// Second model adapter is wired in S12; report unavailable cleanly until then.
		return worker.Model_Config{}, settings.model_name(choice)
	}
	return worker.Model_Config{}, ""
}

@(private = "file")
format_model_dir :: proc(models_dir: string, name: string, buf: []u8) -> string {
	trimmed := strings.trim_right(models_dir, "/")
	if len(trimmed) == 0 {
		return fmt.bprintf(buf, "%s", name)
	}
	return fmt.bprintf(buf, "%s/%s", trimmed, name)
}

@(private = "file")
_keep_model_import :: proc() -> model.Adapter {
	return zenz_metal.adapter()
}
