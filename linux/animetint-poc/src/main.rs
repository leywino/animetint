//! AnimeTint Linux — feasibility proof of concept.
//!
//! Demonstrates the whole rendering path of the Android app on Wayland/Hyprland:
//! a transparent, click-through, always-on-top layer-shell surface per output,
//! painting the tint, vignette and animated seed-42 film grain in premultiplied
//! alpha through `wl_shm`.
//!
//! This binary is deliberately standalone and disposable: it exists to measure
//! what the protocol can and cannot do before the real port is built.

mod dart_random;
mod filter;
mod render;

use std::fs;
use std::time::{Duration, Instant};

use smithay_client_toolkit::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay_client_toolkit::reexports::calloop::EventLoop;
use smithay_client_toolkit::reexports::calloop_wayland_source::WaylandSource;
use smithay_client_toolkit::{
    compositor::{CompositorHandler, CompositorState},
    delegate_registry,
    globals::ProvidesBoundGlobal,
    output::{OutputHandler, OutputState},
    registry::{ProvidesRegistryState, RegistryState},
    registry_handlers,
    shell::{
        wlr_layer::{
            Anchor, KeyboardInteractivity, Layer, LayerShell, LayerShellHandler, LayerSurface,
            LayerSurfaceConfigure,
        },
        WaylandSurface,
    },
    shm::{
        slot::{Buffer, SlotPool},
        Shm, ShmHandler,
    },
};
use wayland_client::{
    globals::registry_queue_init,
    protocol::{wl_output, wl_region, wl_shm, wl_surface},
    Connection, Dispatch, QueueHandle,
};

use filter::FilterState;
use render::{GrainTile, Renderer};

const NAMESPACE: &str = "animetint-poc";
/// 42 ms — the app's 24 fps film jitter interval.
const FRAME_INTERVAL: Duration = Duration::from_millis(42);
/// How often the harness checks the deadline (only used with `--seconds`).
const EXIT_TICK: Duration = Duration::from_millis(100);

fn main() {
    let args = match Args::parse(std::env::args().skip(1)) {
        Ok(args) => args,
        Err(err) => {
            eprintln!("animetint-poc: {err}");
            eprintln!();
            usage();
            std::process::exit(2);
        }
    };
    if args.help {
        usage();
        return;
    }
    if let Err(err) = run(args) {
        eprintln!("animetint-poc: {err}");
        std::process::exit(1);
    }
}

fn usage() {
    eprintln!(
        "animetint-poc — transparent click-through Wayland overlay (feasibility test)

USAGE:
    animetint-poc [OPTIONS]

FILTER (same model, defaults and ranges as the Android app):
    --tint-intensity F     tint opacity, 0.0..0.85   [default 0.15]
    --noise F              grain strength, 0.0..0.60 [default 0.08]
    --grain-scale F        grain size, 0.5..3.0      [default 1.0]
    --vignette F           vignette, 0.0..1.0        [default 0.0]
    --color HEX            tint colour RRGGBB        [default FFB74D]
    --blend NAME           soft-light|overlay|multiply|screen [default soft-light]
    --animate              enable the 24 fps film jitter
    --preset NAME          builtin-90s-cel-anime|builtin-warm-manga|builtin-vhs-retro|
                           builtin-oled-night|builtin-sunset-lo-fi

TEST HARNESS:
    --seconds F            exit after F seconds and print RESULT
    --stats                print RESULT on exit (implied by --seconds)
    --ready-file PATH      write PATH once the first frame is on screen
    --list-outputs         print outputs and exit
    --probe                print the compositor's globals (protocol support) and exit
    --only-output NAME     restrict the overlay to one output
    --layer NAME           overlay|top|bottom|background        [default overlay]
    --quiet                only print RESULT/READY lines
    --help                 show this help"
    );
}

struct Args {
    filter: FilterState,
    animating: bool,
    seconds: Option<f32>,
    stats: bool,
    ready_file: Option<String>,
    list_outputs: bool,
    probe: bool,
    only_output: Option<String>,
    layer: Layer,
    quiet: bool,
    help: bool,
}

impl Args {
    fn parse<I: Iterator<Item = String>>(mut argv: I) -> Result<Self, String> {
        let mut args = Args {
            filter: FilterState::default(),
            animating: false,
            seconds: None,
            stats: false,
            ready_file: None,
            list_outputs: false,
            probe: false,
            only_output: None,
            layer: Layer::Overlay,
            quiet: false,
            help: false,
        };
        while let Some(arg) = argv.next() {
            let mut value = |name: &str| -> Result<String, String> {
                argv.next().ok_or_else(|| format!("{name} needs a value"))
            };
            match arg.as_str() {
                "--tint-intensity" | "--tint" => {
                    args.filter.tint_intensity = value("--tint-intensity")?.parse().map_err(|_| "invalid tint intensity".to_string())?;
                }
                "--noise" => {
                    args.filter.noise_intensity = value("--noise")?.parse().map_err(|_| "invalid noise".to_string())?;
                }
                "--grain-scale" => {
                    args.filter.grain_scale = value("--grain-scale")?.parse().map_err(|_| "invalid grain scale".to_string())?;
                }
                "--vignette" => {
                    args.filter.vignette_intensity = value("--vignette")?.parse().map_err(|_| "invalid vignette".to_string())?;
                }
                "--color" => {
                    let hex = value("--color")?;
                    args.filter.tint_color =
                        filter::parse_hex_color(&hex).ok_or_else(|| format!("invalid colour {hex:?}"))?;
                }
                "--blend" => {
                    let name = value("--blend")?;
                    let mode = filter::BlendMode::parse(&name).ok_or_else(|| format!("invalid blend {name:?}"))?;
                    args.filter.grain_blend = mode as u8;
                }
                "--animate" => args.animating = true,
                "--seconds" => {
                    args.seconds = Some(value("--seconds")?.parse().map_err(|_| "invalid seconds".to_string())?);
                    args.stats = true;
                }
                "--stats" => args.stats = true,
                "--ready-file" => args.ready_file = Some(value("--ready-file")?),
                "--list-outputs" => args.list_outputs = true,
                "--probe" => args.probe = true,
                "--only-output" => args.only_output = Some(value("--only-output")?),
                "--layer" => {
                    let name = value("--layer")?;
                    args.layer = match name.as_str() {
                        "overlay" => Layer::Overlay,
                        "top" => Layer::Top,
                        "bottom" => Layer::Bottom,
                        "background" => Layer::Background,
                        other => return Err(format!("invalid layer {other:?}")),
                    };
                }
                "--preset" => {
                    let name = value("--preset")?;
                    args.filter = preset(&name).ok_or_else(|| format!("unknown preset {name:?}"))?;
                }
                "--quiet" => args.quiet = true,
                "--help" | "-h" => args.help = true,
                other => return Err(format!("unknown argument {other:?}")),
            }
        }
        args.filter = args.filter.sanitized();
        Ok(args)
    }
}

/// The five built-in presets, values copied from `FilterPreset.builtIns`.
fn preset(id: &str) -> Option<FilterState> {
    let f = |tint_color, tint_intensity, noise_intensity, grain_scale, vignette_intensity| FilterState {
        tint_color,
        tint_intensity,
        noise_intensity,
        grain_scale,
        animate_grain: false,
        grain_blend: 0,
        vignette_intensity,
    };
    Some(match id {
        "builtin-90s-cel-anime" => f(0xFFFF_CA28, 0.12, 0.14, 1.2, 0.20),
        "builtin-warm-manga" => f(0xFFFF_B74D, 0.22, 0.08, 0.8, 0.10),
        "builtin-vhs-retro" => f(0xFF4D_D0E1, 0.10, 0.22, 1.8, 0.35),
        "builtin-oled-night" => f(0xFF12_1212, 0.45, 0.04, 1.0, 0.40),
        "builtin-sunset-lo-fi" => f(0xFFFF_7043, 0.18, 0.12, 1.1, 0.25),
        _ => return None,
    })
}

struct OutputLayer {
    layer: LayerSurface,
    output: wl_output::WlOutput,
    name: String,
    /// Surface-local (logical) size from the last configure.
    width: u32,
    height: u32,
    scale: u32,
    /// Reused across frames; only replaced after the compositor releases it.
    buffer: Option<Buffer>,
    buffer_size: (u32, u32),
}

#[derive(Default)]
struct Stats {
    frames: u64,
    total_render: Duration,
    max_render: Duration,
    bytes: u64,
}

impl Stats {
    fn record(&mut self, took: Duration, bytes: usize) {
        self.frames += 1;
        self.total_render += took;
        if took > self.max_render {
            self.max_render = took;
        }
        self.bytes += bytes as u64;
    }

    fn avg_ms(&self) -> f64 {
        if self.frames == 0 {
            0.0
        } else {
            self.total_render.as_secs_f64() * 1000.0 / self.frames as f64
        }
    }
}

struct App {
    registry_state: RegistryState,
    output_state: OutputState,
    compositor_state: CompositorState,
    shm: Shm,
    layer_shell: LayerShell,
    pool: SlotPool,
    /// Empty input regions must stay alive as long as their surfaces.
    input_regions: Vec<wl_region::WlRegion>,
    layers: Vec<OutputLayer>,
    filter: FilterState,
    renderer: Renderer,
    rng: dart_random::DartRandom,
    jitter: (u32, u32),
    animating: bool,
    layer_kind: Layer,
    only_output: Option<String>,
    quiet: bool,
    ready_file: Option<String>,
    ready_written: bool,
    stats: Stats,
    started: Instant,
    /// Absolute deadline of the next film-jitter frame (24 fps cadence).
    next_frame: Instant,
    exit_after: Option<Instant>,
    exit: bool,
    layers_enabled: bool,
}

impl App {
    fn log(&self, message: impl std::fmt::Display) {
        if !self.quiet {
            println!("{message}");
        }
    }

    /// Advances the film and returns the next absolute deadline.
    ///
    /// The cadence is anchored to absolute time, not to "42 ms after the last
    /// callback finished", so a slow render does not stretch the interval.
    fn on_frame(&mut self) -> Instant {
        self.advance_frame();
        let now = Instant::now();
        let mut next = self.next_frame + FRAME_INTERVAL;
        if next <= now {
            next = now + FRAME_INTERVAL;
        }
        self.next_frame = next;
        next
    }

    fn advance_frame(&mut self) {
        if !self.animating || !self.filter.has_visible_grain() {
            return;
        }
        // Whole-pixel offsets only: the tiled noise must stay crisp.
        self.jitter = (self.rng.next_int(render::TILE_SIZE as u32), self.rng.next_int(render::TILE_SIZE as u32));
        for index in 0..self.layers.len() {
            self.draw_layer(index);
        }
    }

    fn draw_layer(&mut self, index: usize) {
        if index >= self.layers.len() {
            return;
        }
        let App { pool, filter, renderer, layers, jitter, stats, .. } = self;
        let entry = &mut layers[index];
        if entry.width == 0 || entry.height == 0 {
            return;
        }
        let pw = entry.width * entry.scale;
        let ph = entry.height * entry.scale;
        let stride = (pw * 4) as i32;

        // Reuse the previous buffer when the compositor has released it; only
        // allocate a new one after a resize. Writing into a buffer the
        // compositor still displays would tear, and allocating per frame makes
        // the pool grow without bound.
        if entry.buffer.is_none() || entry.buffer_size != (pw, ph) {
            match pool.create_buffer(pw as i32, ph as i32, stride, wl_shm::Format::Argb8888) {
                Ok((buffer, _)) => {
                    entry.buffer = Some(buffer);
                    entry.buffer_size = (pw, ph);
                }
                Err(err) => {
                    eprintln!("animetint-poc: could not create a shm buffer: {err}");
                    return;
                }
            }
        }
        let Some(buffer) = entry.buffer.as_ref() else { return };
        let Some(canvas) = pool.canvas(buffer) else {
            // Still in flight: skip this frame rather than tearing it.
            return;
        };

        let started = Instant::now();
        renderer.render(canvas, pw as usize, ph as usize, entry.scale, filter, *jitter);
        stats.record(started.elapsed(), canvas.len());

        let surface = entry.layer.wl_surface();
        surface.damage_buffer(0, 0, pw as i32, ph as i32);
        if let Err(err) = buffer.attach_to(surface) {
            eprintln!("animetint-poc: could not attach the buffer: {err}");
            return;
        }
        entry.layer.commit();
    }

    fn mark_ready(&mut self) {
        if self.ready_written {
            return;
        }
        self.ready_written = true;
        if let Some(path) = &self.ready_file {
            let _ = fs::write(path, b"ready\n");
        }
        let names: Vec<String> = self
            .layers
            .iter()
            .map(|l| format!("{}={}x{}@{}x", l.name, l.width, l.height, l.scale))
            .collect();
        self.log(format!("READY layer={:?} outputs={}", self.layer_kind, names.join(",")));
    }

    fn should_exit(&self) -> bool {
        self.exit || self.exit_after.is_some_and(|deadline| Instant::now() >= deadline)
    }

    fn report(&self) {
        let wall = self.started.elapsed().as_secs_f64();
        let mut sizes: Vec<String> = Vec::new();
        for l in &self.layers {
            sizes.push(format!("{}:{}x{}@{}", l.name, l.width, l.height, l.scale));
        }
        println!(
            "RESULT frames={} avg_render_ms={:.3} max_render_ms={:.3} rendered_mib={:.1} rss_kb={} cpu_ms={} wall_s={:.2} outputs={} layer={:?}",
            self.stats.frames,
            self.stats.avg_ms(),
            self.stats.max_render.as_secs_f64() * 1000.0,
            self.stats.bytes as f64 / (1024.0 * 1024.0),
            rss_kb(),
            cpu_ms(),
            wall,
            sizes.join(","),
            self.layer_kind
        );
    }
}

impl CompositorHandler for App {
    fn scale_factor_changed(
        &mut self,
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
        _surface: &wl_surface::WlSurface,
        _new_factor: i32,
    ) {
    }

    fn transform_changed(
        &mut self,
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
        _surface: &wl_surface::WlSurface,
        _new_transform: wl_output::Transform,
    ) {
    }

    fn frame(&mut self, _conn: &Connection, _qh: &QueueHandle<Self>, _surface: &wl_surface::WlSurface, _time: u32) {}

    fn surface_enter(
        &mut self,
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
        _surface: &wl_surface::WlSurface,
        _output: &wl_output::WlOutput,
    ) {
    }

    fn surface_leave(
        &mut self,
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
        _surface: &wl_surface::WlSurface,
        _output: &wl_output::WlOutput,
    ) {
    }
}

impl OutputHandler for App {
    fn output_state(&mut self) -> &mut OutputState {
        &mut self.output_state
    }

    fn new_output(&mut self, _conn: &Connection, qh: &QueueHandle<Self>, output: wl_output::WlOutput) {
        if !self.layers_enabled {
            return;
        }
        let info = self.output_state.info(&output);
        let (scale, name) = match info.as_ref() {
            Some(info) => (
                info.scale_factor.max(1) as u32,
                info.name.clone().unwrap_or_else(|| format!("output-{}", info.id)),
            ),
            None => (1, "unknown-output".to_string()),
        };
        if let Some(only) = &self.only_output {
            if only != &name {
                self.log(format!("SKIP output={name} (only-output={only})"));
                return;
            }
        }

        let compositor = match self.compositor_state.bound_global() {
            Ok(compositor) => compositor,
            Err(err) => {
                eprintln!("animetint-poc: wl_compositor unavailable: {err}");
                return;
            }
        };
        // An empty input region is what makes the overlay click-through: the
        // compositor must not deliver any pointer events to this surface.
        let region = compositor.create_region(qh, ());

        let surface = self.compositor_state.create_surface(qh);
        let layer = self.layer_shell.create_layer_surface(
            qh,
            surface,
            self.layer_kind,
            Some(NAMESPACE),
            Some(&output),
        );
        layer.set_anchor(Anchor::TOP | Anchor::BOTTOM | Anchor::LEFT | Anchor::RIGHT);
        // -1: ignore the exclusive zone so the overlay never moves other windows.
        layer.set_exclusive_zone(-1);
        layer.set_keyboard_interactivity(KeyboardInteractivity::None);
        layer.set_size(0, 0);
        let _ = layer.set_buffer_scale(scale);
        layer.set_input_region(Some(&region));
        layer.commit();

        self.input_regions.push(region);
        self.layers.push(OutputLayer {
            layer,
            output,
            name: name.clone(),
            width: 0,
            height: 0,
            scale,
            buffer: None,
            buffer_size: (0, 0),
        });
        self.log(format!("OUTPUT name={name} scale={scale} layer={:?}", self.layer_kind));
    }

    fn update_output(&mut self, _conn: &Connection, _qh: &QueueHandle<Self>, output: wl_output::WlOutput) {
        // Resolution or scale changed: resize buffers and repaint.
        let info = self.output_state.info(&output);
        let Some(info) = info else { return };
        let scale = info.scale_factor.max(1) as u32;
        let logical = info.logical_size.unwrap_or((0, 0));
        for index in 0..self.layers.len() {
            if self.layers[index].output != output {
                continue;
            }
            if self.layers[index].scale != scale {
                self.layers[index].scale = scale;
                let _ = self.layers[index].layer.set_buffer_scale(scale);
            }
            if logical.0 > 0 && logical.1 > 0 {
                self.layers[index].width = logical.0 as u32;
                self.layers[index].height = logical.1 as u32;
            }
            self.log(format!(
                "OUTPUT-UPDATE name={} scale={scale} logical={}x{}",
                self.layers[index].name, logical.0, logical.1
            ));
            self.draw_layer(index);
        }
    }

    fn output_destroyed(&mut self, _conn: &Connection, _qh: &QueueHandle<Self>, output: wl_output::WlOutput) {
        let before = self.layers.len();
        self.layers.retain(|entry| entry.output != output);
        if self.layers.len() != before {
            self.log("OUTPUT-DESTROYED");
        }
    }
}

impl LayerShellHandler for App {
    fn closed(&mut self, _conn: &Connection, _qh: &QueueHandle<Self>, layer: &LayerSurface) {
        self.layers.retain(|entry| &entry.layer != layer);
        self.log("LAYER-CLOSED");
        if self.layers.is_empty() {
            self.exit = true;
        }
    }

    fn configure(
        &mut self,
        _conn: &Connection,
        qh: &QueueHandle<Self>,
        layer: &LayerSurface,
        configure: LayerSurfaceConfigure,
        _serial: u32,
    ) {
        let Some(index) = self.layers.iter().position(|entry| &entry.layer == layer) else {
            return;
        };

        let scale = self
            .output_state
            .info(&self.layers[index].output)
            .map(|info| info.scale_factor.max(1) as u32)
            .unwrap_or(self.layers[index].scale);
        if scale != self.layers[index].scale {
            self.layers[index].scale = scale;
            let _ = self.layers[index].layer.set_buffer_scale(scale);
        }

        let (mut width, mut height) = configure.new_size;
        if width == 0 || height == 0 {
            if let Some((lw, lh)) = self
                .output_state
                .info(&self.layers[index].output)
                .and_then(|info| info.logical_size)
            {
                if width == 0 && lw > 0 {
                    width = lw as u32;
                }
                if height == 0 && lh > 0 {
                    height = lh as u32;
                }
            }
        }
        if width == 0 || height == 0 {
            return;
        }

        self.layers[index].width = width;
        self.layers[index].height = height;
        self.log(format!("CONFIGURE name={} size={width}x{height} scale={scale}", self.layers[index].name));

        self.draw_layer(index);
        self.mark_ready();
        let _ = qh;
    }
}

impl ShmHandler for App {
    fn shm_state(&mut self) -> &mut Shm {
        &mut self.shm
    }
}

/// `wl_region` has no events; this impl only exists so the empty click-through
/// input region can be created from the bound `wl_compositor`.
impl Dispatch<wl_region::WlRegion, ()> for App {
    fn event(
        _state: &mut App,
        _proxy: &wl_region::WlRegion,
        _event: wl_region::Event,
        _data: &(),
        _conn: &Connection,
        _qhandle: &QueueHandle<App>,
    ) {
    }
}

delegate_registry!(App);

impl ProvidesRegistryState for App {
    fn registry(&mut self) -> &mut RegistryState {
        &mut self.registry_state
    }

    registry_handlers![OutputState];
}

smithay_client_toolkit::delegate_dispatch2!(App);

fn run(args: Args) -> Result<(), String> {
    let conn = Connection::connect_to_env()
        .map_err(|err| format!("cannot connect to a Wayland compositor: {err}"))?;
    let (globals, mut event_queue) =
        registry_queue_init(&conn).map_err(|err| format!("cannot read the registry: {err}"))?;
    if args.probe {
        let mut names: Vec<String> = globals
            .contents()
            .clone_list()
            .into_iter()
            .map(|global| format!("{} v{}", global.interface, global.version))
            .collect();
        names.sort();
        for name in names {
            println!("GLOBAL {name}");
        }
        return Ok(());
    }

    let qh = event_queue.handle();

    let compositor_state = CompositorState::bind(&globals, &qh)
        .map_err(|err| format!("wl_compositor unavailable: {err}"))?;
    let layer_shell = LayerShell::bind(&globals, &qh).map_err(|err| {
        format!(
            "zwlr_layer_shell_v1 unavailable ({err}). This compositor cannot host a \
             full-display overlay client; see docs for the GNOME/KDE fallbacks."
        )
    })?;
    let shm = Shm::bind(&globals, &qh).map_err(|err| format!("wl_shm unavailable: {err}"))?;

    let pool = SlotPool::new(2560 * 1440 * 4, &shm).map_err(|err| format!("cannot create the shm pool: {err}"))?;

    let mut app = App {
        registry_state: RegistryState::new(&globals),
        output_state: OutputState::new(&globals, &qh),
        compositor_state,
        shm,
        layer_shell,
        pool,
        input_regions: Vec::new(),
        layers: Vec::new(),
        filter: args.filter,
        renderer: Renderer::new(GrainTile::generate()),
        rng: dart_random::DartRandom::new(0x5EED_1234_ABCD_0001_u64 as i64),
        jitter: (0, 0),
        animating: args.animating,
        layer_kind: args.layer,
        only_output: args.only_output.clone(),
        quiet: args.quiet,
        ready_file: args.ready_file.clone(),
        ready_written: false,
        stats: Stats::default(),
        started: Instant::now(),
        next_frame: Instant::now() + FRAME_INTERVAL,
        exit_after: args.seconds.map(|s| Instant::now() + Duration::from_secs_f32(s.max(0.0))),
        exit: false,
        layers_enabled: !args.list_outputs,
    };

    // First pass binds outputs and creates one surface per output.
    event_queue.roundtrip(&mut app).map_err(|err| format!("initial roundtrip failed: {err}"))?;
    event_queue.roundtrip(&mut app).map_err(|err| format!("configure roundtrip failed: {err}"))?;

    if args.list_outputs {
        for output in app.output_state.outputs() {
            if let Some(info) = app.output_state.info(&output) {
                println!(
                    "OUTPUT name={} logical={:?} scale={} transform={:?} model={}",
                    info.name.unwrap_or_else(|| "?".into()),
                    info.logical_size,
                    info.scale_factor,
                    info.transform,
                    info.model
                );
            }
        }
        return Ok(());
    }

    if app.layers.is_empty() {
        return Err("no layer surfaces were created for any output".to_string());
    }

    app.log(format!(
        "filter tint=0x{:08X} tintIntensity={} noise={} grainScale={} vignette={} blend={} animate={}",
        app.filter.tint_color,
        app.filter.tint_intensity,
        app.filter.noise_intensity,
        app.filter.grain_scale,
        app.filter.vignette_intensity,
        app.filter.blend().name(),
        app.animating
    ));

    let mut event_loop: EventLoop<App> = EventLoop::try_new().map_err(|err| format!("event loop: {err}"))?;
    let handle = event_loop.handle();
    WaylandSource::new(conn, event_queue)
        .insert(handle.clone())
        .map_err(|err| format!("cannot register the Wayland source: {err}"))?;

    if args.animating {
        handle
            .insert_source(Timer::from_duration(FRAME_INTERVAL), |_, _, app: &mut App| {
                TimeoutAction::ToInstant(app.on_frame())
            })
            .map_err(|err| format!("cannot register the animation timer: {err}"))?;
    }

    if args.seconds.is_some() {
        handle
            .insert_source(Timer::from_duration(EXIT_TICK), |_, _, _app: &mut App| {
                TimeoutAction::ToDuration(EXIT_TICK)
            })
            .map_err(|err| format!("cannot register the exit timer: {err}"))?;
    }

    let signal = event_loop.get_signal();
    event_loop
        .run(None::<Duration>, &mut app, move |app| {
            if app.should_exit() {
                signal.stop();
            }
        })
        .map_err(|err| format!("event loop failed: {err}"))?;

    if args.stats {
        app.report();
    }
    Ok(())
}

fn read_status_fields() -> Vec<String> {
    let stat = fs::read_to_string("/proc/self/stat").unwrap_or_default();
    match stat.rsplit_once(')') {
        Some((_, rest)) => rest.split_whitespace().map(|s| s.to_string()).collect(),
        None => Vec::new(),
    }
}

/// Resident set size in KiB.
fn rss_kb() -> u64 {
    let statm = fs::read_to_string("/proc/self/statm").unwrap_or_default();
    let pages: u64 = statm
        .split_whitespace()
        .nth(1)
        .and_then(|v| v.parse().ok())
        .unwrap_or(0);
    pages * 4 // 4 KiB pages
}

/// Process CPU time (user + system) in milliseconds.
fn cpu_ms() -> u64 {
    let fields = read_status_fields();
    // After the comm field: [0]=state ... utime is field 14 overall -> index 11.
    let utime: u64 = fields.get(11).and_then(|v| v.parse().ok()).unwrap_or(0);
    let stime: u64 = fields.get(12).and_then(|v| v.parse().ok()).unwrap_or(0);
    // CLK_TCK is 100 on Linux x86_64.
    (utime + stime) * 10
}
