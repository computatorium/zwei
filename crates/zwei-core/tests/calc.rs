use std::{fs, path::PathBuf, process::Command};
use zwei_core::Core;

/// A scratch root, holding the env lock for as long as the test uses it:
/// tests run in parallel and every core reads its paths from the environment.
struct Scratch {
    dir: PathBuf,
    _env: std::sync::MutexGuard<'static, ()>,
}

fn env_lock() -> std::sync::MutexGuard<'static, ()> {
    static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
    LOCK.lock().unwrap_or_else(|e| e.into_inner())
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

fn boot() -> (Scratch, std::rc::Rc<Core>) {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    let root = Scratch {
        dir: PathBuf::from(std::str::from_utf8(&temp.stdout).unwrap().trim()),
        _env: env_lock(),
    };
    fs::create_dir_all(root.dir.join("config")).unwrap();
    std::env::set_var("ZWEI_CONFIG_DIR", root.dir.join("config"));
    std::env::set_var("ZWEI_DATA_DIR", root.dir.join("data"));
    std::env::set_var("HOME", &root.dir);
    let core = Core::new(None);
    core.boot();
    (root, core)
}

/// Setup shared by the calculator checks: fixed exchange rates and no network.
const SETUP: &str = r#"
    zwei.http.get = function() error("no network in tests") end
    local R = require "zwei.builtin.calc.rates"
    R.current = { at = os.time(), date = "2026-12-01", rates = { EUR = 1, USD = 1.25, GBP = 0.8, JPY = 160, INR = 100 } }
    require("zwei.builtin.calc.units").set_rates(R.current.rates)
    query = require("zwei.builtin.calc").sources[1].query
    ctx = { set = function() end }
"#;

/// Input → title and subtitle (a prefix) of the first row; a lone input expects no row at all.
const CASES: &str = r##"
  return {
    { "1+2", "3", "1+2" },
    { "0.1+0.2", "0.3", "0.1+0.2" },
    { "2^10", "1,024", "2^10" },
    { "2 ** 8", "256", "2 ** 8" },
    { "-2^2", "-4", "-2^2" },
    { "(-2)^2", "4", "(-2)^2" },
    { "2pi", "6.2831853072", "2pi" },
    { "3(4+1)", "15", "3(4+1)" },
    { "(1+2)(3+4)", "21", "(1+2)(3+4)" },
    { "2 * (3 + 4)", "14", "2 * (3 + 4)" },
    { "((2+3)*4", "20", "((2+3)*4" },
    { "1/3", "0.3333333333", "1/3" },
    { "2/3", "0.6666666667", "2/3" },
    { "10 % 3", "1", "10 % 3" },
    { "10 mod 3", "1", "10 mod 3" },
    { "-7 mod 3", "2", "-7 mod 3" },
    { "5!", "120", "5!" },
    { "10!", "3,628,800", "10!" },
    { "20!", "2.43290200817664 × 10¹⁸", "20!" },
    { "1e3", "1,000", "1e3" },
    { "1e20", "1 × 10²⁰", "1e20" },
    { "1e-9", "1 × 10⁻⁹", "1e-9" },
    { "2.5e-3 * 4", "0.01", "2.5e-3 * 4" },
    { "123456789 * 987654321", "1.21932631112635 × 10¹⁷", "123456789 * 987654321" },
    { "1 billion / 3", "333,333,333.333333", "1 billion / 3" },
    { "1,234.5 * 2", "2,469", "1,234.5 * 2" },
    { "1.234,5 * 2", "2,469", "1.234,5 * 2" },
    { "1,000,000 / 4", "250,000", "1,000,000 / 4" },
    { "1_000 + 1", "1,001", "1_000 + 1" },
    { "max(1,5,3)", "5", "max(1,5,3)" },
    { "min(3, 1, 2)", "1", "min(3, 1, 2)" },
    { "sqrt(2)", "1.4142135624", "sqrt(2)" },
    { "sqrt 16 + 9", "13", "sqrt 16 + 9" },
    { "√81", "9", "√81" },
    { "cbrt(27)", "3", "cbrt(27)" },
    { "cube root of 27", "3", "cube root of 27" },
    { "square root of 16", "4", "square root of 16" },
    { "ln(e)", "1", "ln(e)" },
    { "log(1000)", "3", "log(1000)" },
    { "log2(8)", "3", "log2(8)" },
    { "log(8, 2)", "3", "log(8, 2)" },
    { "exp(1)", "2.7182818285", "exp(1)" },
    { "abs(-5)", "5", "abs(-5)" },
    { "round(3.14159, 2)", "3.14", "round(3.14159, 2)" },
    { "floor(2.7)", "2", "floor(2.7)" },
    { "ceil(2.1)", "3", "ceil(2.1)" },
    { "gcd(12, 18)", "6", "gcd(12, 18)" },
    { "lcm(4, 6)", "12", "lcm(4, 6)" },
    { "sin(pi/2)", "1", "sin(pi/2)" },
    { "cos(0)", "1", "cos(0)" },
    { "sin 30°", "0.5", "sin 30°" },
    { "sin(30 deg)", "0.5", "sin(30 deg)" },
    { "tan 45°", "1", "tan 45°" },
    { "asin(0.5) to deg", "30 degrees", "0.5235987756" },
    { "sin 90", "0.8939966636", "sin 90" },
    { "pi", "3.1415926536", "pi" },
    { "tau", "6.2831853072", "tau" },
    { "phi", "1.6180339887", "phi" },
    { "2e", "5.4365636569", "2e" },
    { "0xff", "255", "0xff" },
    { "0xff + 1", "256", "0xff + 1" },
    { "0b1010 + 0xF", "25", "0b1010 + 0xF" },
    { "0o17", "15", "0o17" },
    { "255 in hex", "0xFF", "255" },
    { "255 to binary", "0b11111111", "255" },
    { "255 in oct", "0o377", "255" },
    { "0.75 to fraction", "3/4", "0.75" },
    { "0.25 to %", "25%", "0.25" },
    { "1/3 to 3 decimals", "0.333", "0.3333333333" },
    { "pi to 4 dp", "3.1416", "3.1415926536" },
    { "1234567 in sci", "1.234567 × 10⁶", "1,234,567" },
    { "1 << 4", "16", "1 << 4" },
    { "6 & 3", "2", "6 & 3" },
    { "6 | 3", "7", "6 | 3" },
    { "5 xor 3", "6", "5 xor 3" },
    { "5 plus 3 times 2", "11", "5 plus 3 times 2" },
    { "10 divided by 4", "2.5", "10 divided by 4" },
    { "6 multiplied by 7", "42", "6 multiplied by 7" },
    { "5 squared", "25", "5 squared" },
    { "2 cubed", "8", "2 cubed" },
    { "2 to the power of 10", "1,024", "2 to the power of 10" },
    { "half of 80", "40", "half of 80" },
    { "a third of 90", "30", "a third of 90" },
    { "twice 21", "42", "twice 21" },
    { "3 x 4", "12", "3 x 4" },
    { "3x4", "12", "3x4" },
    { "what is 2+2", "4", "2+2" },
    { "what's 6*7?", "42", "6*7" },
    { "calculate 7*6", "42", "7*6" },
    { "=2+2", "4", "2+2" },
    { "2+2=", "4", "2+2" },
    { "15% of 80", "12", "15% of 80" },
    { "80 + 15%", "92", "80 + 15%" },
    { "80 - 15%", "68", "80 - 15%" },
    { "15% off 80", "68", "15% off 80" },
    { "5% on 200", "210", "5% on 200" },
    { "20 is what % of 80", "25%", "20 is what % of 80" },
    { "what % of 80 is 20", "25%", "what % of 80 is 20" },
    { "30 is what percent of 120", "25%", "30 is what percent of 120" },
    { "20 as a percentage of 80", "25%", "20 as a percentage of 80" },
    { "30 is 20% of what", "150", "30 is 20% of what" },
    { "50% of 20 km", "10 kilometers", "6.21371 miles" },
    { "$20 + 15%", "23.00 USD", "$20 + 15%" },
    { "1.8 m to ft", "5.90551 feet", "1.8 meters" },
    { "10 km", "6.21371 miles", "10 kilometers" },
    { "5 ft 10 in to cm", "177.8 centimeters", "5.83333 feet" },
    { "5'10\" in cm", "177.8 centimeters", "5.83333 feet" },
    { "6' 2\"", "1.8796 meters", "6.16667 feet" },
    { "1h 30m in seconds", "5,400 seconds", "1.5 hours" },
    { "180 cm in ft and in", "5 feet 10.87 inches", "180 centimeters" },
    { "1 mi in ft and in", "5,280 feet", "1 mile" },
    { "60 mph in m/s", "26.8224 meters per second", "60 miles per hour" },
    { "100kph to mph", "62.1371 miles per hour", "100 kilometers per hour" },
    { "10 m/s^2 to ft/s^2", "32.8084 feet per second squared", "10 meters per second squared" },
    { "3 kWh in J", "10,800,000 joules", "3 kilowatt-hours" },
    { "5 km + 300 m", "5.3 kilometers", "3.29327 miles" },
    { "1 mile + 1 km", "1.62137 miles", "2.60934 kilometers" },
    { "100 km / 2 h", "50 kilometers per hour", "31.0686 miles per hour" },
    { "50 km/h * 2 h", "100 kilometers", "62.1371 miles" },
    { "2 m * 3 m", "6 square meters", "64.5835 square feet" },
    { "3 ft * 2 ft", "6 square feet", "0.557418 square meters" },
    { "70 kg / (1.8 m)^2", "21.6049 kilograms per square meter", "70 kg / (1.8 m)^2" },
    { "1 kg * 9.8 m/s^2", "9.8 newtons", "2.20313 pounds-force" },
    { "12 V / 2 Ω", "6 amperes", "12 V / 2 Ω" },
    { "120 V * 2 A", "240 watts", "120 V * 2 A" },
    { "1 GB / 10 MB/s", "100 seconds", "1 GB / 10 MB/s" },
    { "3 kWh / 2 h", "1.5 kilowatts", "2.01153 horsepower" },
    { "-40 °C to F", "-40 degrees Fahrenheit", "-40 degrees Celsius" },
    { "100 F to C", "37.7778 degrees Celsius", "100 degrees Fahrenheit" },
    { "98.6 fahrenheit in celsius", "37 degrees Celsius", "98.6 degrees Fahrenheit" },
    { "20 degrees celsius to f", "68 degrees Fahrenheit", "20 degrees Celsius" },
    { "0 K to °C", "-273.15 degrees Celsius", "0 kelvins" },
    { "273.15 K in C", "0 degrees Celsius", "273.15 kelvins" },
    { "20 °C + 5 °C", "25 degrees Celsius", "77 degrees Fahrenheit" },
    { "37c", "98.6 degrees Fahrenheit", "37 degrees Celsius" },
    { "3 GB in MiB", "2,861.02 mebibytes", "3 gigabytes" },
    { "1 TB in GiB", "931.323 gibibytes", "1 terabyte" },
    { "8 bits in bytes", "1 byte", "8 bits" },
    { "1 Gbps to MB/s", "125 megabytes per second", "1 gigabit per second" },
    { "100 Mbps in MB/s", "12.5 megabytes per second", "100 megabits per second" },
    { "8 L/100km to mpg", "29.4018 miles per gallon", "8 liters per 100 kilometers" },
    { "30 mpg to L/100km", "7.84049 liters per 100 kilometers", "30 miles per gallon" },
    { "1 nautical mile in km", "1.852 kilometers", "1 nautical mile" },
    { "1 light year in km", "9,460,730,000,000 kilometers", "1 light-year" },
    { "1 pc in ly", "3.26156 light-years", "1 parsec" },
    { "1 au in km", "149,598,000 kilometers", "1 astronomical unit" },
    { "1 inch in mm", "25.4 millimeters", "1 inch" },
    { "1 yard to feet", "3 feet", "1 yard" },
    { "72 inches in feet", "6 feet", "72 inches" },
    { "72 in in ft", "6 feet", "72 inches" },
    { "12 in to ft", "1 foot", "12 inches" },
    { "1 µm to nm", "1,000 nanometers", "1 micrometer" },
    { "1 um to mm", "0.001 millimeters", "1 micrometer" },
    { "1 kilometre to metres", "1,000 meters", "1 kilometer" },
    { "3 KM to MI", "1.86411 miles", "3 kilometers" },
    { "1 acre in m²", "4,046.86 square meters", "1 acre" },
    { "1 ha to acres", "2.47105 acres", "1 hectare" },
    { "500 sq ft to m2", "46.4515 square meters", "500 square feet" },
    { "10 m² to sq ft", "107.639 square feet", "10 square meters" },
    { "2 m^2 to ft^2", "21.5278 square feet", "2 square meters" },
    { "1 cubic foot in liters", "28.3168 liters", "1 cubic foot" },
    { "1000 m^3 to l", "1,000,000 liters", "1,000 cubic meters" },
    { "1 gallon to liters", "3.78541 liters", "1 gallon" },
    { "1 imperial gallon to liters", "4.54609 liters", "1 imperial gallon" },
    { "2 fl oz to ml", "59.1471 milliliters", "2 fluid ounces" },
    { "1 tbsp to tsp", "3 teaspoons", "1 tablespoon" },
    { "1/2 cup to ml", "118.294 milliliters", "0.5 cups" },
    { "1 cup + 2 tbsp in ml", "266.162 milliliters", "1.125 cups" },
    { "1 l in cups", "4.22675 cups", "1 liter" },
    { "1 stone to kg", "6.35029 kilograms", "1 stone" },
    { "5 lbs", "2.26796 kilograms", "5 pounds" },
    { "1 ton to kg", "907.185 kilograms", "1 ton" },
    { "1 tonne in lb", "2,204.62 pounds", "1 tonne" },
    { "10 kg in lb and oz", "22 pounds 0.74 ounces", "10 kilograms" },
    { "1 oz to ml", "29.5735 milliliters", "1 fluid ounce" },
    { "1 carat in g", "0.2 grams", "1 carat" },
    { "1 bar to psi", "14.5038 pounds per square inch", "1 bar" },
    { "30 psi in kPa", "206.843 kilopascals", "30 pounds per square inch" },
    { "1 atm in mmHg", "760 millimeters of mercury", "1 atmosphere" },
    { "1 kcal to kJ", "4.184 kilojoules", "1 kilocalorie" },
    { "1 BTU to kWh", "0.000293071 kilowatt-hours", "1 British thermal unit" },
    { "1 hp in kW", "0.7457 kilowatts", "1 horsepower" },
    { "10 Nm to lbf ft", "7.37562 pound-force feet", "10 newton meters" },
    { "1 kgf in N", "9.80665 newtons", "1 kilogram-force" },
    { "60 Hz to rpm", "3,600 revolutions per minute", "60 hertz" },
    { "pi rad to deg", "180 degrees", "3.14159 radians" },
    { "1 turn in degrees", "360 degrees", "1 turn" },
    { "90 minutes in hours and minutes", "1 hour 30 minutes", "90 minutes" },
    { "100000 s in d h min s", "1 day 3 hours 46 minutes 40 seconds", "100,000 seconds" },
    { "2 weeks + 3 days in days", "17 days", "2.42857 weeks" },
    { "3 hours + 45 minutes", "3.75 hours", "3 hours + 45 minutes" },
    { "1 year in days", "365.243 days", "1 year" },
    { "1 g/cm3 to kg/m3", "1,000 kilograms per cubic meter", "1 gram per cubic centimeter" },
    { "1 knot to km/h", "1.852 kilometers per hour", "1 knot" },
    { "9.8 m/s² to g", "0.999322 standard gravities", "9.8 meters per second squared" },
    { "12 pt to px", "16 pixels", "12 points" },
    { "2 em to px at 18px", "36 pixels", "2 ems" },
    { "how many feet in a mile", "5,280 feet", "1 mile" },
    { "how many ounces in a pound", "16 ounces", "1 pound" },
    { "1.5 million", "1,500,000", "1.5 million" },
    { "2 dozen", "24", "2 dozen" },
    { "5k", "5,000", "5k" },
    { "20 usd to eur", "16.00 EUR", "20.00 USD" },
    { "€15 in gbp", "12.00 GBP", "15.00 EUR" },
    { "5 pounds to usd", "7.81 USD", "5.00 GBP" },
    { "5 pounds to kg", "2.26796 kilograms", "5 pounds" },
    { "100 yen to dollars", "0.7812 USD", "100.00 JPY" },
    { "10 USD + 5 EUR", "16.25 USD", "10 USD + 5 EUR" },
    { "$100 in inr", "8,000.00 INR", "100.00 USD" },
    { "5 kg to m", "Can't convert kilograms to meters", "" },
    { "1 m + 1 kg", "Can't add meters and kilograms", "" },
    { "10 km to s", "Can't convert kilometers to seconds", "" },
    { "42" },
    { "-5" },
    { "3.14" },
    { "1,000" },
    { "1000" },
    { "100%" },
    { "e" },
    { "sign in" },
    { "log in" },
    { "4 in a row" },
    { "1 in 5" },
    { "5 to 10" },
    { "iphone 15" },
    { "windows 11" },
    { "top 10 movies" },
    { "covid-19" },
    { "web3" },
    { "A4" },
    { "3 apples" },
    { "1.2.3" },
    { "192.168.1.1" },
    { "2024-01-05" },
    { "12/25/2024" },
    { "1990-2024" },
    { "555-123-4567" },
    { "1-800-555-1234" },
    { "10:30" },
    { "1st" },
    { "21st" },
    { "2 pm" },
    { "9am" },
    { "4K" },
    { "5G" },
    { "8gb" },
    { "7 days" },
    { "90 min" },
    { "10-15 minutes" },
    { "2-3 days" },
    { "1/0" },
  }
"##;

#[test]
fn calculator_cases() {
    let (_root, core) = boot();
    let lua = core.lua();
    lua.load(SETUP).exec().unwrap();
    let failures: String = lua
        .load(format!(
            r#"
            local cases = (function() {CASES} end)()
            local bad = {{}}
            for _, c in ipairs(cases) do
              local ok, items = pcall(query, c[1], ctx)
              local it = ok and items[1]
              local got = not ok and ("error: " .. tostring(items)) or it and it.title or "(no row)"
              if got ~= (c[2] or "(no row)") or (it and c[3] and (it.subtitle or ""):sub(1, #c[3]) ~= c[3]) then
                bad[#bad + 1] = c[1] .. " → " .. got .. " | " .. tostring(it and it.subtitle)
              end
            end
            return #cases .. " cases\n" .. table.concat(bad, "\n")
            "#
        ))
        .eval()
        .unwrap();
    let (count, bad) = failures.split_once('\n').unwrap();
    assert!(count.trim_end_matches(" cases").parse::<usize>().unwrap() >= 150);
    assert!(bad.is_empty(), "calculator mismatches:\n{bad}");
}

#[test]
fn calculator_rows_actions_and_api() {
    let (_root, core) = boot();
    let lua = core.lua();
    lua.load(SETUP).exec().unwrap();
    let out: String = lua
        .load(
            r#"
            local out = {}
            local function say(...) out[#out + 1] = table.concat({ ... }, " ") end
            local it = query("1.8 m to ft", ctx)[1]
            local names = {}
            for _, a in ipairs(it.actions) do names[#names + 1] = a[1] end
            say(it.text, table.concat(names, ","))
            local pushed
            zwei.push = function(v) pushed = v end
            it.drill()
            local miles
            for _, x in ipairs(pushed.items) do if x.title:find("^[%d.]+ miles$") then miles = x.title end end
            say(#pushed.items > 10 and "many" or "few", miles)
            local hex = query("0xff + 1", ctx)
            say(hex[1].title, hex[2].title)
            local money = query("20 usd to eur", ctx)[1]
            say(money.title, money.subtitle)
            local r = zwei.calc.eval("180 cm in ft and in")
            say(r.title, r.plain, r.kind)
            r = zwei.calc.eval("42")
            say(r.value, r.kind)
            local none, why = zwei.calc.eval("5 kg to m")
            say(tostring(none), why)
            r = zwei.calc.eval("1,5 + 1", { dec = "," })
            say(r.title)
            r = zwei.calc.eval("1.234,5 * 2", { dec = "," })
            say(r.title)
            return table.concat(out, "\n")
            "#,
        )
        .eval()
        .unwrap();
    assert_eq!(
        out,
        [
            "5.90551 Copy as Shown,Copy with Unit,Paste,Open in Calculator",
            "many 0.00111847 miles",
            "256 0x100",
            "16.00 EUR 20.00 USD · ECB rate of 2026-12-01",
            "5 feet 10.87 inches 5 ft 10.87 in length",
            "42 number",
            "nil Can't convert kilograms to meters",
            "2,5",
            "2.469",
        ]
        .join("\n")
    );
}

#[test]
fn calculator_offline_and_speed() {
    let (_root, core) = boot();
    let lua = core.lua();
    lua.load(SETUP).exec().unwrap();
    let offline: String = lua
        .load(
            r#"
            local R = require "zwei.builtin.calc.rates"
            R.current = nil
            require("zwei.builtin.calc.units").set_rates(nil)
            local _, items = zwei._task.run(function() return query("20 usd to eur", ctx) end)
            return items[1].title .. " | " .. tostring(items[1].disabled)
            "#,
        )
        .eval()
        .unwrap();
    assert_eq!(
        offline,
        "Exchange rates are unavailable | No exchange rates"
    );
    let micros: f64 = lua
        .load(
            r#"
            local inputs = { "1.8 m to ft", "5 ft 10 in to cm", "sqrt 16 + 9", "15% of 80", "100 km / 2 h",
                             "iphone 15", "sign in", "2024-01-05", "1h 30m in seconds", "3 GB in MiB" }
            query("warm up", ctx)
            local n, t = 0, os.clock()
            for _ = 1, 200 do
              for _, s in ipairs(inputs) do query(s, ctx) n = n + 1 end
            end
            return (os.clock() - t) / n * 1e6
            "#,
        )
        .eval()
        .unwrap();
    eprintln!("calculator: {micros:.1} µs per query");
    assert!(micros < 2000.0, "{micros} µs per query");
}

#[test]
fn calculator_env_pad_and_spans() {
    let (_root, core) = boot();
    let lua = core.lua();
    lua.load(SETUP).exec().unwrap();
    let out: String = lua
        .load(
            r##"
            local out = {}
            local env = { vars = {}, funcs = {} }
            for _, s in ipairs { "x = 5", "2x + 1", "f(t) = t^2 + 1", "f(3)", "ans * 2", "5 choose 2", "npr(5, 2)",
                                 "median(1, 5, 3, 9)", "stdev(2, 4, 4, 4, 5, 5, 7, 9)", "6 and 3", "~5", "clamp(15, 0, 10)" } do
              local r, why = zwei.calc.eval(s, { env = env })
              out[#out + 1] = r and r.title or ("nil " .. tostring(why))
            end
            local pad = zwei.calc.pad("# Costs\nRent: 1200\nFood: 300 // weekly\ntotal\naverage\n\nline2 * 12\n1 m + 1 kg\nfood + bar\nBuy 3 apples")
            for _, l in ipairs(pad.lines) do out[#out + 1] = l.kind .. ":" .. (l.text or l.err or "") end
            for _, s in ipairs(zwei.spans.of("5 km to mi")) do out[#out + 1] = s[1] .. "-" .. s[2] .. s[3] end
            out[#out + 1] = tostring(zwei._spans("20 °C to F"))
            out[#out + 1] = tostring(#zwei.spans.of("iphone 15"))
            return table.concat(out, "\n")
            "##,
        )
        .eval()
        .unwrap();
    assert_eq!(
        out,
        [
            "5",
            "11",
            "f(t)",
            "10",
            "20",
            "10",
            "20",
            "4",
            "2.1380899353",
            "2",
            "-6",
            "10",
            "heading:",
            "result:1,200",
            "result:300",
            "result:1,500",
            "result:750",
            "blank:",
            "result:14,400",
            "error:Can't add meters and kilograms",
            "error:Unknown name food",
            "prose:",
            "1-1number",
            "3-4unit",
            "6-7keyword",
            "9-10unit",
            "[0,2,\"number\",3,2,\"unit\",6,2,\"keyword\",9,1,\"unit\"]",
            "0",
        ]
        .join("\n")
    );
}
