import SwiftUI

/// Animated weather graphics card for the tactical deck: big condition icon,
/// temperature readout, stat row, and 8-slot hourly strip. Animated with a
/// slow drifting cloud layer + falling rain/snow only when the condition
/// calls for it (static sunshine otherwise). Ticks at ~2fps via TimelineView
/// so animation is cheap on device.
struct HUDWeatherCard: View {
    let payload: WeatherPayload

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(payload.city.uppercased())
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
            HStack(alignment: .center, spacing: 14) {
                WeatherConditionArt(code: payload.code, size: 84)
                VStack(alignment: .leading, spacing: 2) {
                    Text(payload.tempText)
                        .font(BroBuddyHUD.mono(34))
                        .foregroundColor(BroBuddyHUD.text)
                    Text(payload.conditionLabel.uppercased())
                        .font(BroBuddyHUD.mono(11))
                        .tracking(2)
                        .foregroundColor(BroBuddyHUD.ice)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 18) {
                stat("FEELS", payload.feelsText)
                stat("HUM", payload.humidityText)
                stat("WIND", payload.windText)
            }
            if !payload.hourly.isEmpty {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(payload.hourly) { slot in
                        VStack(spacing: 4) {
                            Text(slot.time)
                                .font(BroBuddyHUD.mono(8))
                                .foregroundColor(BroBuddyHUD.muted)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(BroBuddyHUD.blue.opacity(0.85))
                                .frame(width: 14, height: slot.barHeight)
                            Text(slot.temp)
                                .font(BroBuddyHUD.mono(8))
                                .foregroundColor(BroBuddyHUD.text)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .hudGlass()
    }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(BroBuddyHUD.mono(8)).tracking(1.6).foregroundColor(BroBuddyHUD.muted)
            Text(v).font(BroBuddyHUD.mono(11)).foregroundColor(BroBuddyHUD.text)
        }
    }
}

/// Condition art: sun / cloud / rain / snow / storm drawn from WMO code.
struct WeatherConditionArt: View {
    let code: Int
    let size: CGFloat

    private var isRain: Bool { (51...67).contains(code) || (80...82).contains(code) }
    private var isSnow: Bool { (71...77).contains(code) || code == 85 || code == 86 }
    private var isStorm: Bool { code >= 95 }
    private var isCloud: Bool { code == 2 || code == 3 || code == 45 || code == 48 }
    private var isSun: Bool { !isRain && !isSnow && !isStorm && !isCloud }

    var body: some View {
        ZStack {
            if isSun {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(red: 1, green: 0.85, blue: 0.4), Color(red: 1, green: 0.6, blue: 0.15, opacity: 0.15)],
                            center: .center, startRadius: 0, endRadius: size / 2
                        )
                    )
                    .frame(width: size, height: size)
                    .shadow(color: Color(red: 1, green: 0.7, blue: 0.2, opacity: 0.7), radius: 14)
            } else {
                TimelineView(.animation(minimumInterval: 0.5)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, sz in
                        // drifting cloud puffs
                        let dx = CGFloat(sin(t * 0.6)) * 5
                        for (i, r) in [0.30, 0.24, 0.20].enumerated() {
                            let cx = sz.width * (0.32 + Double(i) * 0.16) + dx * Double(i + 1) / 3
                            let cy = sz.height * 0.38 + CGFloat(i % 2) * 6
                            let circle = Path(ellipseIn: CGRect(x: cx - sz.width * r / 2, y: cy - sz.width * r / 2, width: sz.width * r, height: sz.width * r))
                            ctx.fill(circle, with: .color(BroBuddyHUD.ice.opacity(0.9)))
                        }
                        if isSun == false && (isCloud) {
                            // sun peeking behind cloud
                            let sun = Path(ellipseIn: CGRect(x: sz.width * 0.62, y: sz.height * 0.08, width: sz.width * 0.3, height: sz.width * 0.3))
                            ctx.fill(sun, with: .color(Color(red: 1, green: 0.8, blue: 0.35, opacity: 0.85)))
                        }
                        // precipitation
                        if isRain || isStorm {
                            for i in 0..<14 {
                                let fx = Double(i) * 0.075
                                let fall = (t * 0.9 + Double(i) * 0.37).truncatingRemainder(dividingBy: 1.0)
                                var p = Path()
                                let x = sz.width * CGFloat(fx) + dx * 0.3
                                let y = sz.height * (0.55 + 0.4 * CGFloat(fall))
                                p.move(to: CGPoint(x: x, y: y))
                                p.addLine(to: CGPoint(x: x - 3, y: y + 9))
                                ctx.stroke(p, with: .color(isStorm ? BroBuddyHUD.cyan : BroBuddyHUD.blue), lineWidth: 1.6)
                            }
                        } else if isSnow {
                            for i in 0..<12 {
                                let fx = Double(i) * 0.083
                                let fall = (t * 0.35 + Double(i) * 0.53).truncatingRemainder(dividingBy: 1.0)
                                let sway = CGFloat(sin(t * 1.4 + Double(i))) * 4
                                let dot = Path(ellipseIn: CGRect(
                                    x: sz.width * CGFloat(fx) + sway,
                                    y: sz.height * (0.55 + 0.4 * CGFloat(fall)),
                                    width: 3, height: 3))
                                ctx.fill(dot, with: .color(.white))
                            }
                        }
                    }
                }
            }
            if isStorm {
                // lightning bolt
                Path { p in
                    p.move(to: CGPoint(x: size * 0.52, y: size * 0.5))
                    p.addLine(to: CGPoint(x: size * 0.42, y: size * 0.72))
                    p.addLine(to: CGPoint(x: size * 0.5, y: size * 0.72))
                    p.addLine(to: CGPoint(x: size * 0.4, y: size * 0.95))
                }
                .stroke(Color(red: 1, green: 0.85, blue: 0.3), lineWidth: 2.5)
                .shadow(color: Color(red: 1, green: 0.9, blue: 0.3), radius: 6)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Decoded weather payload from the server `get_weather` hud object.
struct WeatherPayload {
    struct HourSlot: Identifiable {
        let id = UUID()
        let time: String
        let temp: String
        let barHeight: CGFloat
    }
    let city: String
    let tempText: String
    let feelsText: String
    let humidityText: String
    let windText: String
    let conditionLabel: String
    let code: Int
    let hourly: [HourSlot]
    let lat: Double?
    let lon: Double?

    static func decode(_ json: String) -> WeatherPayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "weather" else { return nil }
        let num = { (k: String) -> Double? in
            if let d = obj[k] as? Double { return d }
            if let i = obj[k] as? Int { return Double(i) }
            if let n = obj[k] as? NSNumber { return n.doubleValue }
            return nil
        }
        let city = (obj["city"] as? String) ?? "UNKNOWN"
        let code: Int = (obj["code"] as? Int) ?? ((obj["code"] as? NSNumber)?.intValue ?? 0)
        let t = num("temp_c")
        let hourlyRaw = (obj["hourly"] as? [[String: Any]]) ?? []
        let temps = hourlyRaw.compactMap { h -> Double? in
            if let d = h["temp_c"] as? Double { return d }
            if let i = h["temp_c"] as? Int { return Double(i) }
            return (h["temp_c"] as? NSNumber)?.doubleValue
        }
        let lo = temps.min() ?? (t ?? 0), hi = temps.max() ?? (t ?? 1)
        let span = max(hi - lo, 1)
        let slots = hourlyRaw.prefix(8).map { h -> HourSlot in
            let tt = (h["time"] as? String) ?? "--:--"
            let tv: Double = (h["temp_c"] as? Double) ?? ((h["temp_c"] as? NSNumber)?.doubleValue ?? 0)
            return HourSlot(time: tt, temp: "\(Int(round(tv)))°", barHeight: CGFloat(8 + 44 * (tv - lo) / span))
        }
        let fmt = { (v: Double?) -> String in v.map { "\(Int(round($0)))°C" } ?? "--" }
        return WeatherPayload(
            city: city,
            tempText: fmt(t),
            feelsText: fmt(num("feels_like_c")),
            humidityText: num("humidity").map { "\(Int($0))%" } ?? "--",
            windText: num("wind_kmh").map { "\(Int($0)) KM/H" } ?? "--",
            conditionLabel: Self.label(for: code),
            code: code,
            hourly: slots,
            lat: num("lat"),
            lon: num("lon")
        )
    }

    static func label(for code: Int) -> String {
        switch code {
        case 0: return "Clear sky"
        case 1: return "Mainly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51, 53, 55: return "Drizzle"
        case 56, 57: return "Freezing drizzle"
        case 61, 63, 65: return "Rain"
        case 66, 67: return "Freezing rain"
        case 71, 73, 75, 77: return "Snow"
        case 80, 81, 82: return "Showers"
        case 85, 86: return "Snow showers"
        case 95: return "Thunderstorm"
        case 96, 99: return "Storm + hail"
        default: return "Unknown"
        }
    }
}
