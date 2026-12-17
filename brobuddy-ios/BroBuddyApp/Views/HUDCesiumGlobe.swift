import SwiftUI

/// Full-viewport CesiumJS 3D globe. Stays up when command cards hide.
struct HUDCesiumGlobe: View {
    var payload: EarthPayload?
    var light: Bool = false
    /// WebGL must not keep drawing a hidden, occluded or backgrounded window.
    @ObservedObject private var visibility = AppVisibility.shared

    var body: some View {
        HUDHTMLPreview(
            html: Self.html(payload: payload, light: light),
            baseURL: URL(string: "https://cdnjs.cloudflare.com/ajax/libs/cesium/1.124.0/")!,
            live: visibility.isLive
        )
        .id(Self.routeId(payload: payload, light: light))
        .ignoresSafeArea()
    }

    static func routeId(payload: EarthPayload?, light: Bool) -> String {
        guard let p = payload else { return light ? "empty-light" : "empty-dark" }
        return String(format: "%.4f,%.4f,%.4f,%.4f,%@,%@,%d",
                      p.origin.lat, p.origin.lon, p.dest.lat, p.dest.lon,
                      p.origin.name, p.dest.name, light ? 1 : 0)
    }

    static func html(payload: EarthPayload?, light: Bool) -> String {
        let json: String = {
            guard let p = payload else { return "null" }
            func esc(_ s: String) -> String {
                s.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
            }
            return String(format:
                "{\"oLat\":%.5f,\"oLon\":%.5f,\"oName\":\"%@\",\"dLat\":%.5f,\"dLon\":%.5f,\"dName\":\"%@\"}",
                p.origin.lat, p.origin.lon, esc(p.origin.name),
                p.dest.lat, p.dest.lon, esc(p.dest.name))
        }()
        let bg = light ? "#dce8f5" : "#02050a"
        let ocean = light ? "#7eafd4" : "#0a3a6e"
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <script>window.CESIUM_BASE_URL='https://cdnjs.cloudflare.com/ajax/libs/cesium/1.124.0/';</script>
        <link rel="stylesheet" href="https://cdnjs.cloudflare.com/ajax/libs/cesium/1.124.0/Widgets/widgets.css">
        <style>
          html,body,#m{margin:0;height:100%;width:100%;background:\(bg);overflow:hidden}
          .cesium-viewer-bottom,.cesium-viewer-toolbar,.cesium-widget-credits,
          .cesium-widget-errorPanel{display:none!important}
          .cesium-viewer,.cesium-widget,.cesium-widget canvas{width:100%;height:100%}
          .map-modes{position:absolute;top:14px;right:16px;z-index:10;display:flex;gap:2px;background:rgba(2,5,10,.78);border:1px solid rgba(56,189,248,.32);border-radius:6px;padding:3px;backdrop-filter:blur(10px);-webkit-backdrop-filter:blur(10px);box-shadow:0 4px 16px rgba(0,0,0,.4);user-select:none}
          \(light ? "html .map-modes{background:rgba(220,232,245,.88);border-color:rgba(2,132,199,.35);box-shadow:0 4px 16px rgba(0,0,0,.1)}" : "")
          .map-btn{appearance:none;background:transparent;border:1px solid transparent;color:#94a3b8;font-family:ui-monospace,SFMono-Regular,Menlo,Monaco,Consolas,monospace;font-size:10px;font-weight:600;letter-spacing:.8px;padding:4px 9px;border-radius:4px;cursor:pointer;transition:all .15s ease;line-height:1.2}
          .map-btn:hover{color:#e2e8f0;background:rgba(56,189,248,.08)}
          .map-btn.active{color:#38bdf8;background:rgba(56,189,248,.18);border-color:rgba(56,189,248,.5);box-shadow:0 0 8px rgba(56,189,248,.2)}
          \(light ? ".map-btn{color:#64748b}.map-btn:hover{color:#0f172a;background:rgba(2,132,199,.08)}.map-btn.active{color:#0284c7;background:rgba(2,132,199,.15);border-color:rgba(2,132,199,.5)}" : "")
          @media (max-width:480px){.map-modes{top:8px;right:8px}.map-btn{font-size:9px;padding:3px 6px}}
        </style></head><body>
        <nav class="map-modes" aria-label="Map style">
          <button type="button" class="map-btn active" data-mode="streets" aria-pressed="true">STREETS</button>
          <button type="button" class="map-btn" data-mode="hybrid" aria-pressed="false">HYBRID</button>
          <button type="button" class="map-btn" data-mode="satellite" aria-pressed="false">SATELLITE</button>
        </nav>
        <div id="m"></div>
        <script src="https://cdnjs.cloudflare.com/ajax/libs/cesium/1.124.0/Cesium.js"></script>
        <script>
        (async function() {
          const D = \(json);
          Cesium.Ion.defaultAccessToken = '';
          const viewer = new Cesium.Viewer('m', {
            animation:false, timeline:false, geocoder:false, homeButton:false,
            sceneModePicker:false, baseLayerPicker:false, navigationHelpButton:false,
            fullscreenButton:false, infoBox:false, selectionIndicator:false,
            terrainProvider: new Cesium.EllipsoidTerrainProvider(),
            baseLayer: false,
            // Draw only when something changed (spin, tiles, input); never a free-running 60 fps loop.
            requestRenderMode: true,
            maximumRenderTimeChange: Number.POSITIVE_INFINITY,
            targetFrameRate: 30
          });
          // Swift flips this when the window is hidden/occluded or the app is inactive.
          window.__setLive = function(live) {
            viewer.useDefaultRenderLoop = live;
            viewer.clock.shouldAnimate = live;
            if (live) viewer.scene.requestRender();
          };
          const TILES = 'https://services.arcgisonline.com/ArcGIS/rest/services/';
          const STREETS_URL = TILES + 'World_Street_Map/MapServer/tile/{z}/{y}/{x}';
          const IMAGERY_URL = TILES + 'World_Imagery/MapServer/tile/{z}/{y}/{x}';
          const ROADS_URL = TILES + 'Reference/World_Transportation/MapServer/tile/{z}/{y}/{x}';
          const LABELS_URL = TILES + 'Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}';
          function provider(url) {
            return new Cesium.UrlTemplateImageryProvider({ url: url, maximumLevel: 19 });
          }
          let painted = null;
          try {
            painted = await Cesium.TileMapServiceImageryProvider.fromUrl(
              Cesium.buildModuleUrl('Assets/Textures/NaturalEarthII')
            );
          } catch (e) {}
          function applyMode(mode) {
            while (viewer.imageryLayers.length > 0) {
              viewer.imageryLayers.remove(viewer.imageryLayers.get(0));
            }
            if (painted) viewer.imageryLayers.addImageryProvider(painted);
            if (mode === 'satellite') {
              viewer.imageryLayers.addImageryProvider(provider(IMAGERY_URL));
            } else if (mode === 'hybrid') {
              viewer.imageryLayers.addImageryProvider(provider(IMAGERY_URL));
              viewer.imageryLayers.addImageryProvider(provider(ROADS_URL));
              viewer.imageryLayers.addImageryProvider(provider(LABELS_URL));
            } else {
              mode = 'streets';
              viewer.imageryLayers.addImageryProvider(provider(STREETS_URL));
            }
            document.querySelectorAll('.map-btn').forEach(function(btn) {
              const on = btn.getAttribute('data-mode') === mode;
              btn.classList.toggle('active', on);
              btn.setAttribute('aria-pressed', on ? 'true' : 'false');
            });
            try { localStorage.setItem('jarvis.map_mode', mode); } catch (e) {}
          }
          let initialMode = 'streets';
          try { initialMode = localStorage.getItem('jarvis.map_mode') || 'streets'; } catch (e) {}
          if (initialMode !== 'satellite' && initialMode !== 'hybrid') initialMode = 'streets';
          applyMode(initialMode);
          document.querySelectorAll('.map-btn').forEach(function(btn) {
            btn.addEventListener('click', function() { applyMode(this.getAttribute('data-mode')); });
          });
          const scene = viewer.scene;
          scene.backgroundColor = Cesium.Color.fromCssColorString('\(bg)');
          scene.globe.baseColor = Cesium.Color.fromCssColorString('\(ocean)');
          scene.globe.enableLighting = false;
          scene.globe.showGroundAtmosphere = true;
          scene.globe.depthTestAgainstTerrain = false;
          scene.skyAtmosphere.show = true;
          scene.skyAtmosphere.brightnessShift = 0.2;
          scene.fog.enabled = false;
          viewer.clock.shouldAnimate = true;
          function look() {
            const lon = D ? (D.oLon + D.dLon) / 2 : 20;
            const lat = D ? (D.oLat + D.dLat) / 2 : 12;
            let alt = 16000000;
            if (D) {
              const dLat = D.dLat - D.oLat, dLon = (D.dLon - D.oLon) * Math.cos((D.oLat + D.dLat) * Math.PI / 360);
              const distKm = Math.hypot(dLat, dLon) * 111.32;
              alt = Math.max(120000, Math.min(16000000, distKm * 3200));
            }
            scene.camera.setView({
              destination: Cesium.Cartesian3.fromDegrees(lon, lat, alt)
            });
          }
          look();
          let lastW = 0, lastH = 0;
          function fit() {
            const el = document.getElementById('m');
            const w = el.clientWidth, h = el.clientHeight;
            if (w === lastW && h === lastH) return;
            lastW = w; lastH = h;
            viewer.resize();
          }
          fit();
          if (window.ResizeObserver) {
            new ResizeObserver(fit).observe(document.getElementById('m'));
          }
          viewer.clock.onTick.addEventListener(function() {
            if (window.__spinPaused) return;
            const h = scene.camera.positionCartographic ? scene.camera.positionCartographic.height : 16000000;
            if (h > 2000000) {
              scene.camera.rotate(Cesium.Cartesian3.UNIT_Z, -0.00018);
              scene.requestRender();
            }
          });
          (function() {
            let t = null;
            const el = document.getElementById('m');
            function pause() {
              window.__spinPaused = true;
              if (t) clearTimeout(t);
              t = setTimeout(function(){ window.__spinPaused = false; }, 8000);
            }
            el.addEventListener('pointerdown', pause, {passive: true});
            el.addEventListener('wheel', pause, {passive: true});
          })();
          if (D) {
            viewer.entities.add({
              polyline: {
                positions: Cesium.Cartesian3.fromDegreesArray([D.oLon, D.oLat, D.dLon, D.dLat]),
                width: 3,
                material: Cesium.Color.fromCssColorString('#38bdf8'),
                arcType: Cesium.ArcType.GEODESIC
              }
            });
            function pin(lon, lat, name) {
              viewer.entities.add({
                position: Cesium.Cartesian3.fromDegrees(lon, lat),
                point: { pixelSize: 10, color: Cesium.Color.fromCssColorString('#38bdf8'), outlineColor: Cesium.Color.WHITE, outlineWidth: 1.5 },
                label: {
                  text: (name || '').slice(0, 22),
                  font: '12px monospace',
                  fillColor: Cesium.Color.WHITE,
                  outlineColor: Cesium.Color.BLACK,
                  outlineWidth: 3,
                  style: Cesium.LabelStyle.FILL_AND_OUTLINE,
                  pixelOffset: new Cesium.Cartesian2(0, -16)
                }
              });
            }
            pin(D.oLon, D.oLat, D.oName || 'HERE');
            pin(D.dLon, D.dLat, D.dName || 'DEST');
          }
        })();
        </script></body></html>
        """
    }
}
