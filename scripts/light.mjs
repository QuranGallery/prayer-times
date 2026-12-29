// The light build: the same source without what only `match: 'closest'` needs. Run directly, as `npm run build` does, it
// writes dist/light.js, dist/element-light.js and dist/engine-light.js; scripts/build-drop-in.mjs uses the plugin for the light single files.
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const root = new URL('..', import.meta.url).pathname;
const SWITCH = 'const FITTED = true;';
const MATCH = "'cautious' | 'closest'";

/** Replaces the switch by a constant, so that the minifier drops what is behind it. */
export const light = {
	name: 'light',
	setup(build) {
		build.initialOptions.define = { ...build.initialOptions.define, FITTED: 'false' };
		build.onLoad({ filter: /[\\/](?:engine|index|unpack)\.ts$/ }, ({ path }) => {
			const source = readFileSync(path, 'utf8');
			if (source.split(SWITCH).length !== 2) throw new Error(`${path} should have '${SWITCH}' once`);
			return { contents: source.replace(SWITCH, ''), loader: 'ts' };
		});
	}
};

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
	const common = { absWorkingDir: root, bundle: true, format: 'esm', target: 'es2022', minifySyntax: true, plugins: [light] };
	await build({ ...common, entryPoints: ['src/index.ts'], outfile: 'dist/light.js' });
	await build({ ...common, entryPoints: ['src/element.ts'], outfile: 'dist/element-light.js' });
	await build({ ...common, entryPoints: ['src/engine-light.ts'], outfile: 'dist/engine-light.js' });
	const types = readFileSync(join(root, 'dist/index.d.ts'), 'utf8');
	if (types.split(MATCH).length !== 2) throw new Error(`dist/index.d.ts should have "${MATCH}" once`);
	writeFileSync(join(root, 'dist/light.d.ts'), types.replace(MATCH, "'cautious'"));
	writeFileSync(join(root, 'dist/element-light.d.ts'), "export * from './element.js';\n");
}
