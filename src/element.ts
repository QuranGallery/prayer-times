/// <reference lib="dom" />
/**
 * <prayer-times lat="21.4225" lng="39.8262" time-zone="Asia/Riyadh" method="umm-al-qura"></prayer-times>
 *
 * A timetable for any web page. It takes the font and colours of the page around it.
 */
import { prayerAt, prayerTimes, type PrayerTimesOptions } from './index.js';

const ROWS = ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha'] as const;
type Label = (typeof ROWS)[number] | 'next' | 'locate' | 'denied';

const label = (...t: [string, string, string, string, string, string, string, string, string]) =>
	Object.fromEntries([...ROWS, 'next', 'locate', 'denied'].map((k, i) => [k, t[i]])) as Record<Label, string>;

const ENGLISH = label('Fajr', 'Sunrise', 'Dhuhr', 'Asr', 'Maghrib', 'Isha', 'Next', 'Use my location', 'Your location is not available.');
const LABELS: Record<string, Record<Label, string>> = {
	en: ENGLISH,
	ar: label('الفجر', 'الشروق', 'الظهر', 'العصر', 'المغرب', 'العشاء', 'التالية', 'استخدم موقعي', 'موقعك غير متاح.'),
	ur: label('فجر', 'طلوع آفتاب', 'ظہر', 'عصر', 'مغرب', 'عشاء', 'اگلی', 'میرا مقام استعمال کریں', 'آپ کا مقام دستیاب نہیں۔'),
	tr: label('İmsak', 'Güneş', 'Öğle', 'İkindi', 'Akşam', 'Yatsı', 'Sıradaki', 'Konumumu kullan', 'Konumunuz alınamadı.'),
	id: label('Subuh', 'Terbit', 'Zuhur', 'Asar', 'Magrib', 'Isya', 'Berikutnya', 'Gunakan lokasi saya', 'Lokasi Anda tidak tersedia.'),
	ms: label('Subuh', 'Syuruk', 'Zohor', 'Asar', 'Maghrib', 'Isyak', 'Seterusnya', 'Guna lokasi saya', 'Lokasi anda tidak tersedia.'),
	fr: label('Fajr', 'Chourouk', 'Dhuhr', 'Asr', 'Maghrib', 'Isha', 'Prochaine', 'Utiliser ma position', 'Votre position est indisponible.')
};
/** The tag to format in: pages also write en_US, and a tag that is no language must not cost the visitor the times. */
function language(tag: string): string {
	try {
		return Intl.getCanonicalLocales(tag.replaceAll('_', '-'))[0] ?? 'en';
	} catch {
		return 'en';
	}
}
/** The language of the nearest element that states one, outside the shadow roots around this one too. */
function languageAround(from: Element): string {
	for (let at: Element | undefined = from; at; at = (at.getRootNode() as ShadowRoot).host) {
		const lang = at.closest('[lang]')?.getAttribute('lang');
		if (lang) return lang;
	}
	return navigator.language;
}
const RTL = /^(ar|ur|fa|he|ps|sd|ug|ckb)\b/;

// Size containment leaves the element no width of its own: without the next two rules, flex rows, grids, floats and tables
// would shrink it to nothing.
const STYLE = `
:host { display: block; container-type: inline-size; contain-intrinsic-inline-size: 18em; min-width: 0; max-width: 100%; box-sizing: border-box; color: inherit; font: inherit; line-height: 1.4; --accent: var(--prayer-times-accent, currentColor) }
@supports not (contain-intrinsic-inline-size: 1em) { :host { min-width: 12em } }
:host([hidden]) { display: none }
[part=header] { display: flex; flex-wrap: wrap; justify-content: space-between; gap: 0 1.5em; padding-bottom: .6em }
.place { font-weight: 600; overflow-wrap: anywhere }
.date, .next { opacity: .75 }
.next { width: 100% }
dl { margin: 0; border-top: 1px solid; border-color: color-mix(in srgb, currentColor 22%, transparent) }
dl > div { position: relative; display: flex; justify-content: space-between; gap: 1em; padding: .55em .5em; border-bottom: 1px solid; border-color: inherit }
dd { margin: 0; font-variant-numeric: tabular-nums lining-nums; white-space: nowrap }
[aria-current] { font-weight: 700; background: color-mix(in srgb, var(--accent) 8%, transparent) }
[aria-current]::after { content: ""; position: absolute; inset-inline-start: 0; bottom: -1px; height: 3px; width: calc(var(--passed) * 100%); background: var(--accent) }
button { font: inherit; color: inherit; background: none; border: 1px solid; border-radius: .3em; padding: .6em 1em; min-height: 44px; cursor: pointer }
button:hover { background: color-mix(in srgb, currentColor 8%, transparent) }
button:focus-visible { outline: 3px solid var(--accent); outline-offset: 2px }
p { margin: 0 }
button + p { margin-top: .6em }
dt { overflow-wrap: anywhere }
[tabindex] { outline: none }
@container (min-width: 42em) {
	dl { display: grid; grid-template-columns: repeat(6, minmax(0, 1fr)) }
	dl > div { flex-direction: column; gap: 0; padding: .7em .6em }
	dd { font-size: 1.2em }
}`;

/** A style sheet object, because a strict Content-Security-Policy refuses a <style> element. It serves one document. */
const sheets = new WeakMap<Document, CSSStyleSheet>();
function dress(root: ShadowRoot): void {
	const page = root.ownerDocument;
	// A document that is not shown takes no style sheets. adoptedCallback comes back here when the element leaves it.
	if (!page.defaultView) return;
	const Sheet = page.defaultView.CSSStyleSheet;
	if ('adoptedStyleSheets' in root && 'replaceSync' in Sheet.prototype) {
		let sheet = sheets.get(page);
		if (!sheet) {
			sheets.set(page, (sheet = new Sheet()));
			sheet.replaceSync(STYLE);
		}
		root.adoptedStyleSheets = [sheet];
	} else (root as ShadowRoot).append(el('style', {}, STYLE));
}

/** Changes `old` into `fresh` without replacing what stays, so that focus and a screen reader's place are kept. */
function update(old: Element, fresh: Element): Element {
	const parts = [...fresh.childNodes];
	if (old.tagName !== fresh.tagName || old.childNodes.length !== parts.length) {
		old.replaceWith(fresh);
		return fresh;
	}
	for (const { name } of [...old.attributes]) if (!fresh.hasAttribute(name)) old.removeAttribute(name);
	for (const { name, value } of [...fresh.attributes]) {
		if (name === 'style') (old as HTMLElement).style.cssText = (fresh as HTMLElement).style.cssText;
		else if (old.getAttribute(name) !== value) old.setAttribute(name, value);
	}
	[...old.childNodes].forEach((was, i) => {
		const now = parts[i]!;
		if (was instanceof Element && now instanceof Element) update(was, now);
		else if (was.nodeType !== now.nodeType) was.replaceWith(now);
		else if (was.nodeValue !== now.nodeValue) was.nodeValue = now.nodeValue;
	});
	return old;
}

const el = (tag: string, props: Record<string, string> = {}, ...children: (Node | string)[]): HTMLElement => {
	const node = document.createElement(tag);
	for (const [name, value] of Object.entries(props)) node.setAttribute(name, value);
	node.append(...children);
	return node;
};

function define(): void {
	class PrayerTimesElement extends HTMLElement {
		static observedAttributes = [
			'lat', 'lng', 'time-zone', 'method', 'asr', 'match', 'high-latitude', 'elevation', 'adjustments',
			'place', 'lang', 'clock', 'labels', 'locate'
		];
		#root = this.attachShadow({ mode: 'open' });
		#box: Element | undefined;
		#timer: ReturnType<typeof setTimeout> | undefined;
		#found: { lat: number; lng: number; timeZone: string } | undefined;
		#denied = false;
		#wake = () => {
			if (!document.hidden) this.#render();
		};

		connectedCallback(): void {
			document.addEventListener('visibilitychange', this.#wake);
			this.#render();
		}

		/** Moved to another document, such as a frame's, which refuses this one's style sheet. */
		adoptedCallback(): void {
			if (this.#box) dress(this.#root);
		}

		disconnectedCallback(): void {
			document.removeEventListener('visibilitychange', this.#wake);
			clearTimeout(this.#timer);
		}

		attributeChangedCallback(): void {
			if (this.isConnected) this.#render();
		}

		#render(): void {
			clearTimeout(this.#timer);
			const lang = language(languageAround(this));
			let content: Node[];
			try {
				const labels = { ...(LABELS[lang.toLowerCase().split('-')[0]!] ?? ENGLISH), ...this.#labels() };
				content =
					this.#locates() && !this.#found
						? this.#ask(labels)
						: this.#table(lang, labels);
			} catch (e) {
				// Shown on the page: whoever embeds the element needs to see what to correct.
				content = [el('p', { role: 'alert' }, `prayer-times: ${e instanceof Error ? e.message : String(e)}`)];
			}
			const box = el('div', { part: 'box', dir: RTL.test(lang) ? 'rtl' : 'ltr', lang, ...(this.#found && { tabindex: '-1' }) }, ...content);
			if (this.#box) {
				this.#box = update(this.#box, box);
				return;
			}
			dress(this.#root);
			this.#root.append((this.#box = box));
		}

		#labels(): Partial<Record<Label, string>> {
			const labels = this.#json('labels') ?? {};
			for (const [name, text] of Object.entries(labels))
				if (!Object.hasOwn(ENGLISH, name) || typeof text !== 'string' || !text)
					throw new Error(`labels: ${name} must be one of ${Object.keys(ENGLISH).join(', ')}, with a text`);
			return labels;
		}

		#json(name: string): Record<string, never> | undefined {
			const text = this.getAttribute(name);
			if (!text) return undefined;
			try {
				const value = JSON.parse(text);
				if (typeof value === 'object' && value && !Array.isArray(value)) return value;
				throw value;
			} catch {
				throw new Error(`${name} must be JSON, for example '{"dhuhr": 2}'`);
			}
		}

		/** A place in the attributes comes before the visitor's own. */
		#locates(): boolean {
			return this.hasAttribute('locate') && !this.hasAttribute('lat');
		}

		#ask(labels: Record<Label, string>): Node[] {
			// A mistake in the other attributes shows before the visitor is asked for a location.
			prayerTimes(this.#options());
			const button = el('button', { type: 'button', part: 'button' }, labels.locate);
			button.addEventListener('click', () =>
				navigator.geolocation.getCurrentPosition(
					({ coords }) => {
						const { timeZone } = new Intl.DateTimeFormat().resolvedOptions();
						this.#found = { lat: coords.latitude, lng: coords.longitude, timeZone };
						this.#answer();
					},
					() => {
						this.#denied = true;
						this.#answer();
					}
				)
			);
			return this.#denied ? [button, el('p', { role: 'alert' }, labels.denied)] : [button];
		}

		/** The answer can come late: focus stays with the visitor, unless it was on the button that is now replaced. */
		#answer(): void {
			if (!this.isConnected) return;
			const focused = this.#root.activeElement !== null;
			this.#render();
			if (focused) this.#root.querySelector<HTMLElement>('button, [tabindex]')?.focus();
		}

		#options(): Omit<PrayerTimesOptions, 'date'> {
			const text = (name: string) => this.getAttribute(name) ?? undefined;
			const number = (name: string) => {
				const value = text(name);
				return value === undefined ? undefined : value.trim() === '' ? NaN : Number(value);
			};
			const given = { lat: number('lat'), lng: number('lng'), timeZone: text('time-zone') };
			const options = {
				...(this.#locates() ? (this.#found ?? { lat: 0, lng: 0, timeZone: 'UTC' }) : given),
				method: text('method'),
				asr: text('asr'),
				match: text('match'),
				highLatitude: text('high-latitude'),
				elevation: number('elevation'),
				adjustments: this.#json('adjustments')
			};
			for (const [name, value] of [['lat', options.lat], ['lng', options.lng], ['time-zone', options.timeZone], ['method', options.method]])
				if (value === undefined) throw new Error(`the ${name} attribute is missing`);
			const clock = text('clock');
			if (clock && clock !== '12' && clock !== '24') throw new Error(`clock must be 12 or 24, got ${clock}`);
			// prayerTimes checks every other value itself.
			return options as Omit<PrayerTimesOptions, 'date'>;
		}

		#table(lang: string, labels: Record<Label, string>): Node[] {
			const options = this.#options();
			const { timeZone } = options;
			const now = new Date();
			const today = prayerTimes({ ...options, date: now });
			const yesterday = new Date(Date.parse(today.date) - 86_400_000).toISOString().slice(0, 10);
			const { current, next, nextAt } = prayerAt(options, now);
			const clock = this.getAttribute('clock');
			const time = new Intl.DateTimeFormat(lang, {
				timeZone, hour: 'numeric', minute: '2-digit',
				...(clock && { hourCycle: clock === '24' ? 'h23' : 'h12' })
			});

			const head = el('div', { part: 'header' });
			const place = this.getAttribute('place');
			if (place) head.append(el('span', { class: 'place', part: 'place' }, place));
			const date = new Intl.DateTimeFormat(lang, { timeZone, dateStyle: 'full' });
			head.append(el('span', { class: 'date', part: 'date' }, date.format(now)));
			if (next && nextAt) {
				const minutes = Math.ceil((+nextAt - +now) / 60_000);
				const unit = (n: number, unit: string) =>
					new Intl.NumberFormat(lang, { style: 'unit', unit, unitDisplay: 'short' }).format(n);
				const left = [
					...(minutes >= 60 ? [unit(Math.floor(minutes / 60), 'hour')] : []),
					...(minutes % 60 || minutes < 60 ? [unit(minutes % 60, 'minute')] : [])
				].join(' ');
				head.append(el('span', { class: 'next', part: 'next' }, `${labels.next}: ${labels[next]}${/^(ar|ur)/.test(lang) ? '،' : ','} ${left}`));
			}

			const list = el('dl', { part: 'list' });
			for (const name of ROWS) {
				let at = today[name];
				const row = el('div', { part: name === current ? 'row current' : 'row' });
				if (name === current && at) {
					row.setAttribute('aria-current', 'time');
					// After midnight the Isha that is current began yesterday, and its row shows that start.
					const start = at <= now ? at : prayerTimes({ ...options, date: yesterday })[name];
					at = start ?? at;
					const end = name === 'fajr' ? today.sunrise : nextAt;
					if (start && end) row.style.setProperty('--passed', String(Math.min(1, (+now - +start) / (+end - +start))));
				}
				row.append(el('dt', {}, labels[name]), el('dd', {}, at ? time.format(at) : '–'));
				list.append(row);
			}
			this.#timer = setTimeout(() => this.#render(), 60_000 - (Date.now() % 60_000) + 50);
			return [head, list];
		}
	}
	if (!customElements.get('prayer-times')) customElements.define('prayer-times', PrayerTimesElement);
}

// Loading this file on a server does nothing.
if (typeof HTMLElement !== 'undefined') define();
