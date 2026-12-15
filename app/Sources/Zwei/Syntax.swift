import AppKit

enum Tok: UInt8 {
    case plain, keyword, string, escape, number, comment, doc, docTag, preproc, attr, url, typeDecl, decl, type, function,
         constant, variable, tag, heading, emph, strong, code, add, del, hunk, meta, error, warn, info, debug, punct, mark
}

struct Span {
    var a: Int32, b: Int32, t: Tok
}

private func set(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }
private func u16(_ s: String) -> [UInt16] { Array(s.utf16) }

struct Str {
    var open: [UInt16], close: [UInt16]
    var esc = true, multi = false, interp: [UInt16]? = nil, tok = Tok.string
    init(_ o: String, _ c: String? = nil, esc: Bool = true, multi: Bool = false, interp: String? = nil, tok: Tok = .string) {
        open = u16(o); close = u16(c ?? o); self.esc = esc; self.multi = multi; self.interp = interp.map(u16); self.tok = tok
    }
}

final class Lang {
    let name: String
    var kw = Set<String>(), consts = Set<String>(), values = Set<String>(), types = Set<String>(), builtins = Set<String>()
    var declKw = Set<String>(), typeKw = Set<String>(), keep = Set<String>()
    var line: [[UInt16]] = [], block: [([UInt16], [UInt16])] = [], docLine: [[UInt16]] = [], docBlock: [[UInt16]] = []
    var nest = false, strs: [Str] = [], chars = false, at = Tok.plain, hashAttr = false, preproc = false, hashWord = false
    var dollar = false, upper = true, ci = false, extra = Set<UInt16>(), suffix = Set<UInt16>(), macro = false, lifetime = false
    var atom = false, regex = false, wsHash = false, jsx = false, lisp = false, prime = false

    init(_ name: String, _ build: (Lang) -> Void) {
        self.name = name
        build(self)
    }

    func comments(_ l: [String], _ b: [(String, String)] = [], doc: [String] = [], docBlock: [String] = [], nest: Bool = false) {
        line = l.map(u16); block = b.map { (u16($0.0), u16($0.1)) }; docLine = doc.map(u16); self.docBlock = docBlock.map(u16); self.nest = nest
    }
}

enum Syntax {
    static let cStrs = [Str("\"")]
    static let cKw = "auto break case const continue default do else enum extern for goto if inline register restrict return sizeof static struct switch typedef union volatile while _Alignas _Alignof _Atomic _Generic _Noreturn _Static_assert _Thread_local"
    static let cTypes = "void char short int long float double signed unsigned bool _Bool size_t ssize_t ptrdiff_t intptr_t uintptr_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t wchar_t FILE va_list"
    static let jsKw = "break case catch class const continue debugger default delete do else export extends finally for function if import in instanceof let new return super switch throw try typeof var void while with yield async await of static get set from as"
    static let tsKw = " interface type enum implements namespace declare abstract readonly private protected public keyof infer is asserts satisfies module override unique accessor"

    static let langs: [String: Lang] = {
        var all: [Lang] = []
        func add(_ n: String, _ f: (Lang) -> Void) { all.append(Lang(n, f)) }
        add("swift") { l in
            l.kw = set("associatedtype class deinit enum extension fileprivate func import init inout internal let open operator private precedencegroup protocol public rethrows static struct subscript typealias var break case catch continue default defer do else fallthrough for guard if in repeat return throw switch where while as is throws try async await actor nonisolated isolated some any consume borrowing consuming discard macro package lazy weak unowned mutating nonmutating override final required convenience dynamic optional indirect get set willSet didSet sending")
            l.consts = set("true false nil self Self super")
            l.types = set("Int Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 Double Float CGFloat String Bool Character Void Never Any AnyObject")
            l.declKw = set("func let var case"); l.typeKw = set("class struct enum protocol extension actor typealias associatedtype")
            l.keep = set("static private public internal fileprivate final override mutating lazy weak indirect nonisolated")
            l.comments(["//"], [("/*", "*/")], doc: ["///"], docBlock: ["/**"], nest: true)
            l.strs = [Str("\"\"\"", multi: true, interp: "\\("), Str("\"", interp: "\\(")]
            l.at = .attr; l.hashWord = true
        }
        add("rust") { l in
            l.kw = set("as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static struct super trait type union unsafe use where while yield macro_rules")
            l.consts = set("true false self Self"); l.values = set("Some None Ok Err")
            l.types = set("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str")
            l.builtins = set("println print eprintln format vec panic assert assert_eq assert_ne todo unimplemented unreachable write writeln matches")
            l.declKw = set("fn let const static"); l.typeKw = set("struct enum trait type union mod"); l.keep = set("mut ref pub unsafe async")
            l.comments(["//"], [("/*", "*/")], doc: ["///", "//!"], docBlock: ["/**", "/*!"], nest: true)
            l.strs = [Str("\"", multi: true)]
            l.hashAttr = true; l.macro = true; l.lifetime = true; l.chars = true
        }
        func cfamily(_ l: Lang, cpp: Bool, objc: Bool) {
            var kw = cKw
            if cpp { kw += " alignas alignof and asm catch class concept consteval constexpr constinit const_cast co_await co_return co_yield decltype delete dynamic_cast explicit export friend mutable namespace new noexcept not operator or private protected public reinterpret_cast requires static_assert static_cast template thread_local throw try typeid typename using virtual xor override final" }
            l.kw = set(kw)
            l.consts = set("true false NULL nullptr this" + (objc ? " nil Nil YES NO self super" : ""))
            l.types = set(cTypes + (cpp ? " std string vector map set unordered_map unordered_set shared_ptr unique_ptr weak_ptr optional variant array span string_view" : "")
                + (objc ? " id instancetype SEL BOOL NSInteger NSUInteger CGFloat IMP Class" : ""))
            l.builtins = set("printf fprintf sprintf snprintf malloc calloc realloc free memcpy memset strlen strcmp puts exit abort assert NSLog")
            l.typeKw = set("struct class enum union namespace"); l.keep = set("const static inline")
            l.comments(["//"], [("/*", "*/")], doc: ["///", "//!"], docBlock: ["/**", "/*!"])
            l.strs = cStrs; l.chars = true; l.preproc = true
            if objc { l.at = .keyword }
        }
        add("c") { cfamily($0, cpp: false, objc: false) }
        add("cpp") { cfamily($0, cpp: true, objc: false) }
        add("objc") { cfamily($0, cpp: true, objc: true) }
        add("go") { l in
            l.kw = set("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var")
            l.consts = set("true false nil iota")
            l.types = set("bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any comparable")
            l.builtins = set("append cap clear close complex copy delete imag len make max min new panic print println real recover")
            l.declKw = set("func var const"); l.typeKw = set("type")
            l.comments(["//"], [("/*", "*/")])
            l.strs = [Str("\""), Str("`", esc: false, multi: true)]; l.chars = true
        }
        func js(_ l: Lang, ts: Bool, jsx: Bool) {
            l.kw = set(jsKw + (ts ? tsKw : ""))
            l.consts = set("true false null undefined this NaN Infinity")
            l.types = ts ? set("string number boolean any unknown never object symbol bigint void") : []
            l.builtins = set("console window document globalThis Math JSON Promise Array Object String Number Boolean Map Set WeakMap WeakSet Symbol Error RegExp Date require module exports process")
            l.declKw = set("function const let var"); l.typeKw = set("class interface type enum namespace")
            l.keep = set("async export default declare abstract")
            l.comments(["//"], [("/*", "*/")], docBlock: ["/**"])
            l.strs = [Str("\""), Str("'"), Str("`", multi: true, interp: "${")]
            l.at = .attr; l.regex = true; l.extra = [36]; l.jsx = jsx
        }
        add("js") { js($0, ts: false, jsx: false) }
        add("jsx") { js($0, ts: false, jsx: true) }
        add("ts") { js($0, ts: true, jsx: false) }
        add("tsx") { js($0, ts: true, jsx: true) }
        add("java") { l in
            l.kw = set("abstract assert break case catch class continue default do else enum extends final finally for if implements import instanceof interface native new package private protected public return static strictfp super switch synchronized this throw throws transient try volatile while var record sealed permits yield module requires exports opens uses provides with to transitive const goto")
            l.consts = set("true false null this super")
            l.types = set("boolean byte char short int long float double void String Object Integer Long Double Float Boolean Character List Map Set")
            l.typeKw = set("class interface enum record"); l.keep = set("public private protected static final abstract")
            l.comments(["//"], [("/*", "*/")], docBlock: ["/**"])
            l.strs = [Str("\"\"\"", multi: true), Str("\"")]; l.chars = true; l.at = .attr
        }
        add("kotlin") { l in
            l.kw = set("as break class continue do else for fun if in interface is object package return super this throw try typealias typeof val var when while by catch constructor delegate dynamic field file finally get import init param property receiver set setparam value where actual abstract annotation companion const crossinline data enum expect external final infix inline inner internal lateinit noinline open operator out override private protected public reified sealed suspend tailrec vararg")
            l.consts = set("true false null this super it")
            l.types = set("Int Long Short Byte Double Float Boolean Char String Unit Nothing Any Array List Map Set MutableList MutableMap")
            l.declKw = set("fun val var"); l.typeKw = set("class interface object typealias")
            l.keep = set("private public internal protected override open suspend inline data sealed enum abstract")
            l.comments(["//"], [("/*", "*/")], docBlock: ["/**"], nest: true)
            l.strs = [Str("\"\"\"", esc: false, multi: true, interp: "$"), Str("\"", interp: "$")]; l.chars = true; l.at = .attr
        }
        add("scala") { l in
            l.kw = set("abstract case catch class def do else extends final finally for forSome if implicit import lazy match new object override package private protected return sealed super this throw trait try type val var while with yield given using enum then export end extension inline opaque transparent derives")
            l.consts = set("true false null this super")
            l.declKw = set("def val var"); l.typeKw = set("class trait object type enum")
            l.comments(["//"], [("/*", "*/")], docBlock: ["/**"], nest: true)
            l.strs = [Str("\"\"\"", esc: false, multi: true, interp: "$"), Str("\"", interp: "$")]; l.chars = true; l.at = .attr
        }
        add("groovy") { l in
            l.kw = set("abstract as assert break case catch class continue def default do else enum extends final finally for if implements import in instanceof interface new package private protected public return static super switch this throw throws trait try var void while")
            l.consts = set("true false null this")
            l.declKw = set("def"); l.typeKw = set("class interface enum trait")
            l.comments(["//"], [("/*", "*/")], docBlock: ["/**"])
            l.strs = [Str("\"\"\"", multi: true, interp: "$"), Str("'''", multi: true), Str("\"", interp: "$"), Str("'")]; l.at = .attr
        }
        add("csharp") { l in
            l.kw = set("abstract as base break case catch checked class const continue default delegate do else enum event explicit extern finally fixed for foreach goto if implicit in interface internal is lock namespace new operator out override params private protected public readonly ref return sealed sizeof stackalloc static struct switch throw try typeof unchecked unsafe using virtual volatile while async await record init with when nameof required file get set add remove value global partial where yield dynamic var notnull unmanaged")
            l.consts = set("true false null this base")
            l.types = set("bool byte sbyte char decimal double float int uint long ulong short ushort object string void nint nuint String Object Task List Dictionary")
            l.typeKw = set("class struct interface enum record namespace delegate"); l.keep = set("public private protected internal static sealed abstract partial readonly")
            l.comments(["//"], [("/*", "*/")], doc: ["///"])
            l.strs = [Str("\"\"\"", esc: false, multi: true), Str("\"")]; l.chars = true; l.preproc = true
        }
        add("dart") { l in
            l.kw = set("abstract as assert async await base break case catch class const continue covariant default deferred do dynamic else enum export extends extension external factory final finally for get hide if implements import in interface is late library mixin new on operator part required rethrow return sealed set show static super switch sync this throw try typedef var void when while with yield")
            l.consts = set("true false null this super")
            l.types = set("int double num String bool List Map Set Future Stream Object Never Iterable Function")
            l.declKw = set("var final const"); l.typeKw = set("class mixin enum extension typedef")
            l.comments(["//"], [("/*", "*/")], doc: ["///"], docBlock: ["/**"], nest: true)
            l.strs = [Str("'''", multi: true, interp: "$"), Str("\"\"\"", multi: true, interp: "$"), Str("\"", interp: "$"), Str("'", interp: "$")]; l.at = .attr
        }
        add("php") { l in
            l.kw = set("abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while xor yield")
            l.consts = set("true false null self parent this"); l.types = set("int float string bool array object mixed void never iterable callable")
            l.declKw = set("function fn const"); l.typeKw = set("class interface trait enum"); l.keep = set("public private protected static abstract final")
            l.comments(["//", "#"], [("/*", "*/")], docBlock: ["/**"])
            l.strs = [Str("\"", multi: true, interp: "$"), Str("'", multi: true)]; l.ci = true; l.hashAttr = true; l.dollar = true
        }
        add("python") { l in
            l.kw = set("and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case type")
            l.consts = set("True False None self cls")
            l.types = set("int str float bool bytes bytearray list dict set frozenset tuple object complex type")
            l.builtins = set("abs all any ascii bin breakpoint callable chr classmethod compile delattr dir divmod enumerate eval exec filter format getattr globals hasattr hash help hex id input isinstance issubclass iter len locals map max memoryview min next oct open ord pow print property range repr reversed round setattr slice sorted staticmethod sum super vars zip __import__")
            l.declKw = set("def"); l.typeKw = set("class"); l.keep = set("async")
            l.comments(["#"])
            l.at = .attr
        }
        add("ruby") { l in
            l.kw = set("BEGIN END alias and begin break case class def defined? do else elsif end ensure for if in module next not or redo rescue retry return super then undef unless until when while yield require require_relative include extend prepend attr_accessor attr_reader attr_writer private protected public raise lambda proc loop module_function")
            l.consts = set("true false nil self __FILE__ __LINE__ __method__")
            l.builtins = set("puts print p pp format sprintf gets")
            l.declKw = set("def"); l.typeKw = set("class module")
            l.comments(["#"], [("=begin", "=end")])
            l.strs = [Str("\"", multi: true, interp: "#{"), Str("'", multi: true), Str("`", multi: true, interp: "#{")]
            l.at = .variable; l.atom = true; l.regex = true; l.suffix = [63, 33]; l.dollar = true
        }
        add("lua") { l in
            l.kw = LuaHighlight.keywords
            l.consts = set("true false nil self")
            l.builtins = LuaLexer.builtins
            l.types = LuaLexer.modules
            l.declKw = set("function local"); l.keep = set("function")
            l.comments(["--"], doc: ["---"])
            l.strs = [Str("\""), Str("'")]
        }
        func sh(_ l: Lang) {
            l.kw = set("if then else elif fi for while until do done case esac in function select time coproc return break continue local export readonly declare typeset unset shift exit trap source alias eval exec set setopt autoload zmodload")
            l.consts = set("true false")
            l.builtins = set("echo printf cd pwd ls cat grep egrep sed awk test read wait kill command builtin type which mkdir rmdir rm cp mv touch chmod chown ln find xargs sort uniq head tail cut tr tee curl wget git brew open sudo make cargo swift npm node python3 python pip env jq tar zip unzip ssh scp rsync docker kubectl print")
            l.declKw = set("function")
            l.comments(["#"]); l.wsHash = true; l.dollar = true; l.upper = false; l.extra = [45]
            l.strs = [Str("\"", multi: true, interp: "$"), Str("'", esc: false, multi: true)]
        }
        add("shell") { sh($0) }
        add("fish") { l in
            sh(l)
            l.kw = set("and begin break builtin case command continue else end for function if in not or return set switch while argparse emit status")
        }
        add("ocaml") { l in
            l.kw = set("and as assert asr begin class constraint do done downto else end exception external for fun function functor if in include inherit initializer land lazy let lor lsl lsr lxor match method mod module mutable new nonrec object of open or private rec sig struct then to try type val virtual when while with")
            l.consts = set("true false"); l.types = set("int float string bool char unit list array option ref bytes exn")
            l.declKw = set("let val and"); l.typeKw = set("type module"); l.keep = set("rec mutable")
            l.comments([], [("(*", "*)")], docBlock: ["(**"], nest: true)
            l.strs = [Str("\"", multi: true)]; l.chars = true; l.prime = true
        }
        add("fsharp") { l in
            l.kw = set("abstract and as assert base begin class default delegate do done downcast downto elif else end exception extern for fun function global if in inherit inline interface internal lazy let match member module mutable namespace new not of open or override private public rec return static struct then to try type upcast use val void when while with yield async task")
            l.consts = set("true false null this"); l.types = set("int float string bool char unit list array option seq decimal byte")
            l.declKw = set("let val member"); l.typeKw = set("type module namespace"); l.keep = set("rec mutable inline private")
            l.comments(["//"], [("(*", "*)")], doc: ["///"], nest: true)
            l.strs = [Str("\"\"\"", esc: false, multi: true), Str("\"", multi: true)]; l.chars = true; l.prime = true
        }
        add("haskell") { l in
            l.kw = set("case class data default deriving do else family forall foreign hiding if import in infix infixl infixr instance let mdo module newtype of proc qualified rec then type where as")
            l.consts = set("True False Nothing Just Left Right otherwise")
            l.typeKw = set("data newtype type class instance module")
            l.comments(["--"], [("{-", "-}")], doc: ["-- |", "-- ^"], docBlock: ["{-|"], nest: true)
            l.strs = [Str("\"")]; l.chars = true; l.prime = true
        }
        add("elm") { l in
            l.kw = set("as case else exposing if import in let module of port then type alias where")
            l.consts = set("True False Nothing Just")
            l.typeKw = set("type alias module")
            l.comments(["--"], [("{-", "-}")], docBlock: ["{-|"], nest: true)
            l.strs = [Str("\"\"\"", multi: true), Str("\"")]; l.chars = true
        }
        add("elixir") { l in
            l.kw = set("after alias and case catch cond def defdelegate defexception defguard defguardp defimpl defmacro defmacrop defmodule defoverridable defp defprotocol defstruct do else end fn for if import in not or quote raise receive require rescue try unless unquote use when with")
            l.consts = set("true false nil __MODULE__ __ENV__ __DIR__")
            l.declKw = set("def defp defmacro defmacrop defguard defguardp defdelegate"); l.typeKw = set("defmodule defprotocol defimpl")
            l.comments(["#"])
            l.strs = [Str("\"\"\"", multi: true, interp: "#{", tok: .doc), Str("\"", multi: true, interp: "#{"), Str("'''", multi: true), Str("'")]
            l.at = .attr; l.atom = true; l.suffix = [63, 33]
        }
        add("zig") { l in
            l.kw = set("addrspace align allowzero and anyframe anytype asm async await break callconv catch comptime const continue defer else enum errdefer error export extern fn for if inline linksection noalias noinline nosuspend opaque or orelse packed pub resume return struct suspend switch test threadlocal try union unreachable usingnamespace var volatile while")
            l.consts = set("true false null undefined")
            l.types = set("bool f16 f32 f64 f80 f128 usize isize c_int c_uint c_long c_ulong c_char void noreturn type anyerror comptime_int comptime_float anyopaque u8 u16 u32 u64 u128 i8 i16 i32 i64 i128")
            l.declKw = set("fn const var"); l.keep = set("pub export extern inline")
            l.comments(["//"], doc: ["///", "//!"])
            l.strs = [Str("\"")]; l.chars = true; l.at = .function
        }
        add("sql") { l in
            l.kw = set("select from where and or not insert into values update set delete create table drop alter add column index view join left right inner outer full cross on using group by order having limit offset as distinct union all intersect except null is in like ilike between primary key foreign references default exists case when then else end begin commit rollback transaction with recursive returning if replace trigger function procedure return returns language declare constraint unique check cascade asc desc grant revoke database schema temporary temp materialized over partition window rows range natural lateral do nothing conflict truncate explain analyze vacuum pragma")
            l.consts = set("true false null")
            l.types = set("int integer bigint smallint tinyint serial bigserial varchar char character text boolean bool date time timestamp timestamptz interval numeric decimal real float double precision uuid json jsonb blob bytea money")
            l.builtins = set("count sum avg min max coalesce nullif now lower upper length substr substring trim round cast concat date_trunc extract row_number rank dense_rank lag lead")
            l.comments(["--", "#"], [("/*", "*/")])
            l.strs = [Str("'", esc: false, multi: true), Str("\"", esc: false, tok: .plain), Str("`", esc: false, tok: .plain)]
            l.ci = true; l.upper = false
        }
        add("r") { l in
            l.kw = set("if else repeat while function for in next break return switch library require")
            l.consts = set("TRUE FALSE NULL NA NA_integer_ NA_real_ NA_character_ Inf NaN T F")
            l.builtins = set("c list vector matrix data.frame print paste paste0 cat length sum mean median sd lapply sapply apply")
            l.comments(["#"])
            l.strs = [Str("\""), Str("'")]; l.extra = [46]; l.upper = false
        }
        add("nix") { l in
            l.kw = set("assert else if in inherit let or rec then with import")
            l.consts = set("true false null")
            l.builtins = set("builtins derivation fetchurl fetchTarball fetchGit map toString throw abort baseNameOf dirOf isNull removeAttrs")
            l.comments(["#"], [("/*", "*/")])
            l.strs = [Str("''", multi: true, interp: "${"), Str("\"", multi: true, interp: "${")]; l.extra = [45, 39]; l.upper = false
        }
        add("graphql") { l in
            l.kw = set("query mutation subscription fragment on type interface union enum input scalar schema extend directive implements repeatable")
            l.consts = set("true false null"); l.types = set("Int Float String Boolean ID")
            l.typeKw = set("type interface union enum input scalar fragment"); l.declKw = set("query mutation subscription")
            l.comments(["#"])
            l.strs = [Str("\"\"\"", multi: true, tok: .doc), Str("\"")]; l.at = .attr; l.dollar = true
        }
        add("applescript") { l in
            l.kw = set("about above after against and apart around as aside at back before beginning behind below beneath beside between but by considering contain contains continue copy div does eighth else end equal equals error every exit false fifth first for fourth from front get given global if ignoring in instead into is it its last local me middle mod my ninth not of on onto or out over prop property put ref reference repeat return returning script second set seventh since sixth some tell tenth that the then third through thru timeout times to transaction true try until where while whose with without")
            l.builtins = set("activate quit run launch open close save delete make count exists display dialog notification say do shell log choose")
            l.consts = set("true false missing value me it")
            l.declKw = set("on to"); l.typeKw = set("script"); l.types = set("application string text integer real list record date file alias boolean")
            l.comments(["--", "#"], [("(*", "*)")], nest: true)
            l.strs = [Str("\""), Str("«", "»", esc: false)]; l.ci = true; l.upper = false
        }
        add("lisp") { l in
            l.kw = set("def defn defn- defun defmacro defvar defparameter defconst defonce fn lambda let let* letfn if when unless cond case do progn loop set! setq setf define define-syntax quote quasiquote var while each for match import use require ns and or not begin")
            l.builtins = set("print println map filter reduce first rest cons car cdr list apply concat str format")
            l.consts = set("nil true false t")
            l.comments([";"], [("#|", "|#")], nest: true)
            l.strs = [Str("\"", multi: true)]; l.extra = [45, 33, 63, 42, 47, 62, 60, 61, 43, 58]; l.lisp = true; l.upper = false
        }
        add("janet") { l in
            l.kw = set("def defn defn- defmacro var fn let if when unless cond case do loop while each for match import use set break")
            l.consts = set("nil true false")
            l.comments(["#"])
            l.strs = [Str("\"", multi: true), Str("`", esc: false, multi: true)]; l.extra = [45, 33, 63, 42, 47, 62, 60, 61, 43, 58]; l.lisp = true; l.upper = false
        }
        add("asm") { l in
            l.kw = set("mov movq movl movb movz movk add adds sub subs mul imul div idiv jmp je jne jz jnz jg jl jge jle ja jb call ret push pop cmp test lea and or xor not neg shl shr sar inc dec nop int syscall svc ldr ldp str stp ldrb strb bl blr br b beq bne blt bgt ble bge cbz cbnz adr adrp")
            l.types = set("rax rbx rcx rdx rsi rdi rbp rsp r8 r9 r10 r11 r12 r13 r14 r15 eax ebx ecx edx esi edi ebp esp al bl cl dl sp lr pc fp xzr wzr")
            l.comments([";", "//", "#"], [("/*", "*/")])
            l.strs = [Str("\""), Str("'")]; l.upper = false; l.extra = [46]; l.ci = true
        }
        add("glsl") { l in
            l.kw = set(cKw + " uniform varying attribute in out inout layout fn let var discard precision highp mediump lowp kernel vertex fragment device constant thread threadgroup override loop")
            l.consts = set("true false")
            l.types = set(cTypes + " vec2 vec3 vec4 ivec2 ivec3 ivec4 uvec2 uvec3 uvec4 bvec2 mat2 mat3 mat4 sampler2D samplerCube texture2d float2 float3 float4 half half2 half3 half4 float4x4 f32 i32 u32 f16 vec2f vec3f vec4f array ptr atomic")
            l.declKw = set("fn let var"); l.typeKw = set("struct")
            l.comments(["//"], [("/*", "*/")])
            l.strs = cStrs; l.preproc = true; l.at = .attr
        }
        add("typstc") { l in
            l.kw = set("let set show import include if else for in while return break continue and or not as context")
            l.consts = set("none auto true false")
            l.comments(["//"], [("/*", "*/")])
            l.strs = [Str("\"")]; l.upper = false; l.extra = [45]
        }
        add("text") { _ in }
        return Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    }()

    static let special: Set<String> = ["json", "yaml", "toml", "ini", "env", "markup", "html", "css", "markdown", "diff", "log", "make",
                                       "docker", "latex", "typst", "csv"]

    static let titles: [String: String] = [
        "swift": "Swift", "rust": "Rust", "c": "C", "cpp": "C++", "objc": "Objective-C", "go": "Go", "js": "JavaScript", "jsx": "JSX",
        "ts": "TypeScript", "tsx": "TSX", "java": "Java", "kotlin": "Kotlin", "scala": "Scala", "groovy": "Groovy", "csharp": "C#",
        "dart": "Dart", "php": "PHP", "python": "Python", "ruby": "Ruby", "lua": "Lua", "shell": "Shell", "fish": "Fish", "ocaml": "OCaml",
        "fsharp": "F#", "haskell": "Haskell", "elm": "Elm", "elixir": "Elixir", "zig": "Zig", "sql": "SQL", "r": "R", "nix": "Nix",
        "graphql": "GraphQL", "applescript": "AppleScript", "lisp": "Lisp", "janet": "Janet", "asm": "Assembly", "glsl": "Shader",
        "json": "JSON", "yaml": "YAML", "toml": "TOML", "ini": "Config", "env": "Environment", "markup": "XML", "html": "HTML", "css": "CSS",
        "markdown": "Markdown", "diff": "Diff", "log": "Log", "make": "Makefile", "docker": "Dockerfile", "latex": "LaTeX", "typst": "Typst",
        "csv": "CSV", "text": "Plain Text",
    ]

    static let byExt: [String: String] = {
        var m: [String: String] = [:]
        let groups: [(String, String)] = [
            ("rust", "rs"), ("c", "c h"), ("cpp", "cc cpp cxx c++ hpp hh hxx ipp tpp inl cu cuh"), ("objc", "m mm"), ("swift", "swift swiftinterface"),
            ("go", "go"), ("js", "js mjs cjs"), ("jsx", "jsx"), ("ts", "ts mts cts"), ("tsx", "tsx"), ("java", "java"), ("kotlin", "kt kts"),
            ("scala", "scala sc sbt"), ("groovy", "groovy gradle gvy"), ("csharp", "cs csx"), ("dart", "dart"), ("php", "php phtml"),
            ("python", "py pyi pyw pyx gyp gypi bzl star"), ("ruby", "rb rake gemspec ru podspec"), ("lua", "lua luau rockspec"),
            ("shell", "sh bash zsh ksh command bats"), ("fish", "fish"), ("ocaml", "ml mli mll mly"), ("fsharp", "fs fsi fsx"),
            ("haskell", "hs lhs"), ("elm", "elm"), ("elixir", "ex exs heex"), ("zig", "zig zon"), ("sql", "sql psql mysql"), ("r", "r rmd"),
            ("nix", "nix"), ("graphql", "graphql gql graphqls"), ("applescript", "applescript"), ("lisp", "lisp lsp el scm ss rkt clj cljs cljc edn fnl"),
            ("janet", "janet"), ("asm", "s asm nasm"), ("glsl", "glsl vert frag comp geom wgsl wesl metal hlsl shader"),
            ("json", "json jsonc json5 jsonl ndjson ipynb webmanifest map har geojson babelrc eslintrc prettierrc xcstrings code-workspace"),
            ("yaml", "yml yaml"), ("toml", "toml"), ("ini", "ini cfg conf properties gitconfig editorconfig desktop service inf reg"),
            ("env", "env"), ("markup", "xml plist xib storyboard xsd xsl xslt svg csproj vcxproj resx entitlements xcscheme xcworkspacedata rss atom opml gpx kml dae sdef"),
            ("html", "html htm xhtml vue svelte astro"), ("css", "css scss sass less styl"), ("markdown", "md markdown mdx mkd"),
            ("diff", "diff patch rej"), ("log", "log"), ("make", "mk mak make"), ("docker", "dockerfile containerfile"),
            ("latex", "tex sty cls bib ltx dtx"), ("typst", "typ"), ("csv", "csv tsv psv"),
            ("text", "txt in out text expected stdout stderr rst org adoc asciidoc srt vtt folded l80 lir mir meta changes nfo cmake"),
        ]
        for (lang, exts) in groups { for e in exts.split(separator: " ") { m[String(e)] = lang } }
        return m
    }()

    static let byName: [String: String] = [
        "makefile": "make", "gnumakefile": "make", "justfile": "make", "dockerfile": "docker", "containerfile": "docker",
        "rakefile": "ruby", "gemfile": "ruby", "podfile": "ruby", "brewfile": "ruby", "fastfile": "ruby", "appfile": "ruby",
        "vagrantfile": "ruby", "procfile": "yaml", "cmakelists.txt": "text", "license": "text", "readme": "markdown", "changelog": "markdown",
        ".zshrc": "shell", ".zprofile": "shell", ".zshenv": "shell", ".bashrc": "shell", ".bash_profile": "shell", ".profile": "shell",
        ".gitconfig": "ini", ".gitignore": "ini", ".gitattributes": "ini", ".gitmodules": "ini", ".npmrc": "ini", ".editorconfig": "ini",
        ".dockerignore": "ini", ".htaccess": "ini", ".env": "env", ".envrc": "shell", "cargo.lock": "toml", "flake.lock": "json",
        "package-lock.json": "json", "yarn.lock": "yaml", "pnpm-lock.yaml": "yaml", "go.mod": "text", "go.sum": "text", ".swiftlint.yml": "yaml",
        "config.fish": "fish", "pkgbuild": "shell", "apkbuild": "shell", "info.plist": "markup", "package.resolved": "json",
    ]

    static let aliases: [String: String] = [
        "javascript": "js", "node": "js", "typescript": "ts", "py": "python", "python3": "python", "rb": "ruby", "sh": "shell", "bash": "shell",
        "zsh": "shell", "console": "shell", "shell-session": "shell", "terminal": "shell", "rs": "rust", "c++": "cpp", "objective-c": "objc",
        "objectivec": "objc", "golang": "go", "kt": "kotlin", "cs": "csharp", "c#": "csharp", "yml": "yaml", "xml": "markup", "plist": "markup",
        "svg": "markup", "md": "markdown", "dockerfile": "docker", "makefile": "make", "tex": "latex", "typ": "typst", "patch": "diff",
        "hs": "haskell", "ml": "ocaml", "f#": "fsharp", "ex": "elixir", "exs": "elixir", "gql": "graphql", "jsonc": "json", "json5": "json",
        "dotenv": "env", "scss": "css", "sass": "css", "less": "css", "clj": "lisp", "clojure": "lisp", "scheme": "lisp", "racket": "lisp",
        "elisp": "lisp", "wgsl": "glsl", "metal": "glsl", "hlsl": "glsl", "plaintext": "text", "txt": "text", "conf": "ini", "properties": "ini",
        "vue": "html", "svelte": "html", "apple-script": "applescript", "osascript": "applescript", "text": "text",
    ]

    static func canonical(_ name: String) -> String? {
        let n = name.lowercased()
        if langs[n] != nil || special.contains(n) { return n }
        if let a = aliases[n] { return a }
        return byExt[n]
    }

    static func language(for path: String) -> String? {
        let name = (path as NSString).lastPathComponent.lowercased()
        if let l = byName[name] { return l }
        if name.hasPrefix("dockerfile") || name.hasSuffix(".dockerfile") { return "docker" }
        if name.hasPrefix(".env") { return "env" }
        if name.hasSuffix(".plist.in") || name.hasSuffix(".xml.in") { return "markup" }
        let ext = (name as NSString).pathExtension
        if let l = byExt[ext] { return l }
        if ext.isEmpty, name.hasPrefix(".") { return byExt[String(name.dropFirst())] ?? (name.hasSuffix("rc") ? "shell" : nil) }
        return nil
    }

    static func sniff(_ head: String) -> String? {
        let t = head.prefix(512)
        if t.hasPrefix("#!") {
            let first = t.prefix { $0 != "\n" }
            for (k, v) in [("python", "python"), ("ruby", "ruby"), ("node", "js"), ("deno", "ts"), ("bun", "ts"), ("lua", "lua"), ("fish", "fish"),
                           ("perl", "shell"), ("osascript", "applescript"), ("swift", "swift"), ("php", "php"), ("sh", "shell"), ("elixir", "elixir")]
            where first.contains(k) { return v }
            return "shell"
        }
        let s = t.drop { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\u{feff}" }
        if s.hasPrefix("<?xml") || s.hasPrefix("<plist") || s.hasPrefix("<svg") { return "markup" }
        if s.lowercased().hasPrefix("<!doctype html") || s.hasPrefix("<html") { return "html" }
        if s.hasPrefix("{\"") || s.hasPrefix("[{") || s.hasPrefix("{\n") { return "json" }
        if s.hasPrefix("diff --git") || s.hasPrefix("--- ") && s.contains("\n+++ ") { return "diff" }
        if s.hasPrefix("---\n") || s.hasPrefix("%YAML") { return "yaml" }
        if s.hasPrefix("<?php") { return "php" }
        return nil
    }

    static func title(_ lang: String?) -> String { lang.flatMap { titles[$0] } ?? "Plain Text" }

    // MARK: palette

    private static func dyn(_ light: String, _ dark: String, _ alpha: CGFloat = 1) -> NSColor {
        let gray = NSColor(srgbRed: 0.557, green: 0.557, blue: 0.576, alpha: 1)
        let l = (NSColor(hex: light)!.blended(withFraction: 0.06, of: gray) ?? NSColor(hex: light)!).withAlphaComponent(alpha)
        let d = (NSColor(hex: dark)!.blended(withFraction: 0.14, of: gray) ?? NSColor(hex: dark)!).withAlphaComponent(alpha)
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l }
    }

    static let colors: [Tok: NSColor] = [
        .plain: .labelColor, .keyword: dyn("#9B2393", "#FC5FA3"), .string: dyn("#C41A16", "#FC6A5D"), .escape: dyn("#1C00CF", "#D0BF69"),
        .number: dyn("#1C00CF", "#D0BF69"), .comment: dyn("#5D6C79", "#7E8A96"), .doc: dyn("#5D6C79", "#7E8A96"),
        .docTag: dyn("#4A5560", "#92A1B1"), .preproc: dyn("#643820", "#FD8F3F"), .attr: dyn("#815F03", "#BF8555"),
        .url: dyn("#0E0EFF", "#5482FF"), .typeDecl: dyn("#0B4F79", "#5DD8FF"), .decl: dyn("#0F68A0", "#41A1C0"),
        .type: dyn("#3900A0", "#D0A8FF"), .function: dyn("#6C36A9", "#B386F0"), .constant: dyn("#326D74", "#67B7A4"),
        .variable: dyn("#326D74", "#67B7A4"), .tag: dyn("#9B2393", "#FC5FA3"), .heading: dyn("#0B4F79", "#5DD8FF"),
        .emph: .labelColor, .strong: .labelColor, .code: dyn("#1C00CF", "#D0BF69"), .add: dyn("#1A7F37", "#3FB950"),
        .del: dyn("#CF222E", "#F85149"), .hunk: dyn("#0F68A0", "#41A1C0"), .meta: .labelColor, .error: dyn("#C41A16", "#FF6961"),
        .warn: dyn("#A65E00", "#FFB340"), .info: dyn("#0F68A0", "#41A1C0"), .debug: .secondaryLabelColor,
        .punct: dyn("#000000", "#FFFFFF", 0.62), .mark: dyn("#4A5560", "#92A1B1"),
    ]
    static func codeBg(_ t: Theme) -> NSColor {
        if let bg = t.background, t.material == "solid", let c = bg.blended(withFraction: 0.05, of: t.text) { return c }
        return NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.78) : NSColor(white: 1, alpha: 0.74) }
    }
    static let addBg = dyn("#1A7F37", "#3FB950", 0.12), delBg = dyn("#CF222E", "#F85149", 0.14)
    static let bold: Set<Tok> = [.keyword, .docTag, .typeDecl, .heading, .strong, .meta, .error, .warn, .mark]

    static var fontName: String { Preview.context?.font ?? "" }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let name = fontName
        if !name.isEmpty, let f = NSFont(name: name, size: size) {
            return weight >= .semibold ? NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) : f
        }
        return .monospacedSystemFont(ofSize: size, weight: weight)
    }

    // MARK: highlight

    /// `ink` replaces the system label colour for plain text, so previews follow the theme.
    static func highlight(_ code: String, lang name: String?, size: CGFloat = 12, ink: NSColor = .labelColor) -> NSAttributedString {
        let regular = font(size), heavy = font(size, .semibold)
        let italic = NSFontManager.shared.convert(regular, toHaveTrait: .italicFontMask)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        para.lineBreakMode = .byClipping
        let out = NSMutableAttributedString(string: code, attributes: [.font: regular, .foregroundColor: ink, .paragraphStyle: para])
        guard !Preview.cancelled, Preview.context?.highlight != false else { return out }
        let spans = tokens(code, lang: name)
        out.beginEditing()
        let n = out.length
        for (index, s) in spans.enumerated() {
            if index % 256 == 0 && Preview.cancelled { break }
            let a = Int(s.a), b = min(Int(s.b), n)
            guard b > a else { continue }
            let r = NSRange(location: a, length: b - a)
            let c = colors[s.t] ?? ink
            out.addAttribute(.foregroundColor, value: c == .labelColor ? ink : c, range: r)
            if bold.contains(s.t) { out.addAttribute(.font, value: heavy, range: r) }
            if s.t == .emph { out.addAttribute(.font, value: italic, range: r) }
            if s.t == .add { out.addAttribute(.backgroundColor, value: addBg, range: r) }
            if s.t == .del { out.addAttribute(.backgroundColor, value: delBg, range: r) }
            if s.t == .url { out.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
        }
        out.endEditing()
        return out
    }

    static func tokens(_ code: String, lang name: String?) -> [Span] {
        guard let name, name != "text" || code.contains("://") else { return [] }
        let lx = Lexer(Array(code.utf16))
        lx.run(name, 0, lx.n)
        return lx.spans
    }
}

// MARK: lexer

final class Lexer {
    let u: [UInt16]
    let n: Int
    var spans: [Span] = []
    var depth = 0

    init(_ u: [UInt16]) {
        self.u = u
        n = u.count
        spans.reserveCapacity(n / 4)
    }

    @inline(__always) func at(_ i: Int) -> UInt16 { i >= 0 && i < n ? u[i] : 0 }
    @inline(__always) func put(_ a: Int, _ b: Int, _ t: Tok) {
        if a >= 0 && min(b, n) > a && t != .plain { spans.append(Span(a: Int32(a), b: Int32(min(b, n)), t: t)) }
    }
    @inline(__always) static func digit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    @inline(__always) static func alpha(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127 }
    @inline(__always) static func hex(_ c: UInt16) -> Bool { digit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
    @inline(__always) static func space(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 13 }
    @inline(__always) static func upper(_ c: UInt16) -> Bool { c >= 65 && c <= 90 }

    func starts(_ s: [UInt16], _ i: Int) -> Bool {
        guard i >= 0, i <= n - s.count else { return false }
        for k in 0..<s.count where u[i + k] != s[k] { return false }
        return true
    }
    func starts(_ s: String, _ i: Int) -> Bool {
        guard i >= 0 else { return false }
        var j = i
        for c in s.utf16 {
            guard j < n, u[j] == c else { return false }
            j += 1
        }
        return true
    }
    func eol(_ i: Int, _ e: Int) -> Int {
        var j = i
        while j < e && u[j] != 10 { j += 1 }
        return j
    }
    func word(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF16.self) }
    func skipSpace(_ i: Int, _ e: Int) -> Int {
        var j = i
        while j < e && Lexer.space(u[j]) { j += 1 }
        return j
    }
    func ident(_ i: Int, _ e: Int, _ extra: Set<UInt16> = []) -> Int {
        var j = i
        while j < e && (Lexer.alpha(u[j]) || Lexer.digit(u[j]) || extra.contains(u[j])) { j += 1 }
        return j
    }
    func match(_ i: Int, _ e: Int, _ open: UInt16, _ close: UInt16) -> Int {
        var d = 0, j = i
        while j < e {
            let c = u[j]
            if c == open { d += 1 } else if c == close {
                d -= 1
                if d == 0 { return j }
            } else if (c == 34 || c == 39 || c == 96) && j > i {
                let q = c
                j += 1
                while j < e && u[j] != q && u[j] != 10 {
                    if u[j] == 92 { j += 1 }
                    j += 1
                }
            }
            j += 1
        }
        return e
    }

    func run(_ name: String, _ s: Int, _ e: Int) {
        depth += 1
        defer { depth -= 1 }
        guard depth < 12, s < e else { return }
        switch name {
        case "json": json(s, e)
        case "yaml": yaml(s, e)
        case "toml": toml(s, e)
        case "ini": ini(s, e)
        case "env": env(s, e)
        case "markup": markup(s, e, html: false)
        case "html": markup(s, e, html: true)
        case "css": css(s, e)
        case "markdown": markdown(s, e)
        case "diff": diff(s, e)
        case "log": log(s, e)
        case "make": make(s, e)
        case "docker": docker(s, e)
        case "latex": latex(s, e)
        case "typst": typst(s, e)
        case "csv": csv(s, e)
        case "text": urls(s, e)
        default:
            if let l = Syntax.langs[name] { code(l, s, e) }
        }
    }

    // MARK: generic

    func escape(_ i: Int, _ e: Int) -> Int {
        let c = at(i + 1)
        if c == 117 && at(i + 2) == 123 || c == 120 && at(i + 2) == 123 {
            var j = i + 3
            while j < e && u[j] != 125 && u[j] != 10 { j += 1 }
            return min(e, j + 1)
        }
        if c == 120 { var j = i + 2; while j < min(e, i + 4) && Lexer.hex(u[j]) { j += 1 }; return j }
        if c == 117 { var j = i + 2; while j < min(e, i + 6) && Lexer.hex(u[j]) { j += 1 }; return j }
        if c == 85 { var j = i + 2; while j < min(e, i + 10) && Lexer.hex(u[j]) { j += 1 }; return j }
        if Lexer.digit(c) { var j = i + 1; while j < min(e, i + 4) && Lexer.digit(u[j]) { j += 1 }; return j }
        return min(e, i + 2)
    }

    func string(_ l: Lang?, _ r: Str, _ i0: Int, _ e: Int, skip: Int = 0, hashes: Int = 0, raw: Bool = false) -> Int {
        var close = r.close
        if hashes > 0 { close += Array(repeating: 35, count: hashes) }
        var i = i0 + skip + r.open.count
        var seg = i0
        let tok = r.tok
        while i < e {
            if starts(close, i) {
                i += close.count
                put(seg, i, tok)
                return i
            }
            let c = u[i]
            if c == 10 && !r.multi {
                put(seg, i, tok)
                return i
            }
            if let ip = r.interp, let l {
                let isDollar = ip == [36]
                var hit = starts(ip, i)
                if hashes > 0, ip.first == 92 { hit = c == 92 && starts(Array(repeating: 35, count: hashes) + [40], i + 1) }
                if hit && ip == [123] && at(i + 1) == 123 { i += 2; continue }
                if hit && isDollar {
                    put(seg, i, tok)
                    if at(i + 1) == 123 {
                        let m = match(i + 1, e, 123, 125)
                        put(i, i + 2, .variable)
                        code(l, i + 2, m)
                        put(m, min(e, m + 1), .variable)
                        i = min(e, m + 1)
                    } else if at(i + 1) == 40 && l.name == "shell" {
                        let m = match(i + 1, e, 40, 41)
                        put(i, i + 2, .variable)
                        code(l, i + 2, m)
                        put(m, min(e, m + 1), .variable)
                        i = min(e, m + 1)
                    } else if Lexer.alpha(at(i + 1)) || (l.name == "shell" && (Lexer.digit(at(i + 1)) || "@#?*!$-".utf16.contains(at(i + 1)))) {
                        let j = Lexer.alpha(at(i + 1)) ? ident(i + 1, e) : i + 2
                        put(i, j, .variable)
                        i = j
                    } else {
                        i += 1
                        continue
                    }
                    seg = i
                    continue
                }
                if hit {
                    put(seg, i, tok)
                    let open = hashes > 0 ? i + 1 + hashes : i + ip.count - 1
                    let (o, cl): (UInt16, UInt16) = u[open] == 40 ? (40, 41) : (123, 125)
                    let m = match(open, e, o, cl)
                    put(i, open + 1, .escape)
                    code(l, open + 1, m)
                    put(m, min(e, m + 1), .escape)
                    i = min(e, m + 1)
                    seg = i
                    continue
                }
            }
            if c == 92 && r.esc && !raw {
                put(seg, i, tok)
                var j = escape(i, e)
                if l?.name == "lua", at(i + 1) == 122 {
                    while j < e && (Lexer.space(u[j]) || (10...12).contains(u[j])) { j += 1 }
                }
                put(i, j, .escape)
                i = j
                seg = i
                continue
            }
            if c == 92 && r.esc && raw && hashes == 0 { i += 2; continue }
            i += 1
        }
        put(seg, e, tok)
        return e
    }

    func number(_ i: Int, _ e: Int) -> Int {
        var j = i
        if u[j] == 48, j + 1 < e, "xXbBoO".utf16.contains(u[j + 1]) {
            j += 2
            while j < e && (Lexer.hex(u[j]) || u[j] == 95) { j += 1 }
        } else {
            while j < e && (Lexer.digit(u[j]) || u[j] == 95) { j += 1 }
            if j + 1 < e && u[j] == 46 && Lexer.digit(u[j + 1]) {
                j += 1
                while j < e && (Lexer.digit(u[j]) || u[j] == 95) { j += 1 }
            }
            if j < e && (u[j] == 101 || u[j] == 69) && (Lexer.digit(at(j + 1)) || ((at(j + 1) == 43 || at(j + 1) == 45) && Lexer.digit(at(j + 2)))) {
                j += 2
                while j < e && Lexer.digit(u[j]) { j += 1 }
            }
        }
        while j < e && (Lexer.alpha(u[j]) || Lexer.digit(u[j])) && u[j] != 95 { j += 1 }
        return j
    }

    func commentBody(_ a: Int, _ b: Int, _ t: Tok) {
        put(a, b, t)
        var i = a
        while i < b {
            let c = u[i]
            if c == 64 || (c == 92 && t == .doc), Lexer.alpha(at(i + 1)) {
                let j = ident(i + 1, b)
                let w = word(i + 1, j)
                if t == .doc || ["param", "return", "returns", "throws", "see", "deprecated", "type", "class", "field", "module"].contains(w) {
                    put(i, j, .docTag)
                }
                i = j
                continue
            }
            if c == 45 && t == .doc && at(i + 1) == 32 && Lexer.upper(at(i + 2)) {
                let j = ident(i + 2, b)
                if at(j) == 58 || at(j) == 32 { put(i, j, .docTag) }
                i = j
                continue
            }
            if Lexer.upper(c) && (i == a || !Lexer.alpha(u[i - 1])) {
                let j = ident(i, b)
                if at(j) == 58 && ["MARK", "TODO", "FIXME", "NOTE", "WARNING", "HACK", "XXX", "SAFETY", "BUG"].contains(word(i, j)) {
                    put(i, j + 1, .mark)
                }
                i = j
                continue
            }
            if c == 104 && (starts("https://", i) || starts("http://", i)) {
                var j = i
                while j < b && !Lexer.space(u[j]) && u[j] != 10 && u[j] != 41 && u[j] != 62 { j += 1 }
                put(i, j, .url)
                i = j
                continue
            }
            if c == 96 && t == .doc {
                var j = i + 1
                while j < b && u[j] != 96 && u[j] != 10 { j += 1 }
                if j < b && u[j] == 96 { put(i, j + 1, .docTag); i = j + 1; continue }
            }
            i += 1
        }
    }

    func luaLong(_ i: Int, _ e: Int) -> Int? {
        guard at(i) == 91 else { return nil }
        var k = i + 1
        while k < e && u[k] == 61 { k += 1 }
        guard k < e, u[k] == 91 else { return nil }
        let close = [UInt16(93)] + Array(u[(i + 1)..<k]) + [93]
        var j = k + 1
        while j < e && !starts(close, j) { j += 1 }
        return min(e, j + close.count)
    }

    func comment(_ l: Lang, _ i: Int, _ e: Int) -> Int? {
        if l.name == "lua", at(i) == 45, at(i + 1) == 45, let j = luaLong(i + 2, e) {
            commentBody(i, j, .comment)
            return j
        }
        for (open, close) in l.block where starts(open, i) {
            if l.name == "ruby", i > 0, u[i - 1] != 10 { break }
            let doc = l.docBlock.contains { starts($0, i) } && !(at(i + open.count + 1) == close.last && starts(close, i + open.count))
                && at(i + open.count) != open.last
            var j = i + open.count, d = 1
            while j < e {
                if l.nest && starts(open, j) { d += 1; j += open.count; continue }
                if starts(close, j) {
                    d -= 1
                    j += close.count
                    if d == 0 { break }
                    continue
                }
                j += 1
            }
            j = min(j, e)
            commentBody(i, j, doc ? .doc : .comment)
            return j
        }
        for m in l.line where starts(m, i) {
            if l.wsHash, i > 0, !Lexer.space(u[i - 1]), u[i - 1] != 10, u[i - 1] != 59 { return nil }
            if l.name == "haskell", Lexer.alpha(at(i + 2)) == false, "!#$%&*+./<=>?@\\^|~:".utf16.contains(at(i + 2)) { return nil }
            let j = eol(i, e)
            let doc = l.docLine.contains { starts($0, i) } && at(i + m.count + 1) != m.last
            commentBody(i, j, doc ? .doc : .comment)
            return j
        }
        return nil
    }

    func code(_ l: Lang, _ s: Int, _ e: Int) {
        depth += 1
        defer { depth -= 1 }
        guard depth < 64 else { return }
        var i = s
        var pending: Tok? = nil
        var lineStart = true
        var prev: UInt16 = 0
        var prevWord = ""
        while i < e {
            let c = u[i]
            if c == 10 { lineStart = true; pending = nil; i += 1; continue }
            if Lexer.space(c) { i += 1; continue }
            let wasStart = lineStart
            lineStart = false
            if let j = comment(l, i, e) { i = j; lineStart = true; continue }
            if l.preproc && c == 35 && wasStart {
                var j = i
                repeat {
                    j = eol(j, e)
                    if j < e, j > 0, u[j - 1] == 92 { j += 1 } else { break }
                } while j < e
                put(i, j, .preproc)
                var k = i + 1
                k = skipSpace(k, j)
                let d = ident(k, j)
                if ["include", "import"].contains(word(k, d)) {
                    let a = skipSpace(d, j)
                    if at(a) == 60 || at(a) == 34 {
                        var b = a + 1
                        while b < j && u[b] != (at(a) == 60 ? 62 : 34) { b += 1 }
                        put(a, min(j, b + 1), .string)
                    }
                } else {
                    var q = d
                    while q < j {
                        if u[q] == 34 { let r = string(nil, Str("\""), q, j); q = r; continue }
                        if u[q] == 47 && (at(q + 1) == 47 || at(q + 1) == 42) { commentBody(q, j, .comment); break }
                        q += 1
                    }
                }
                i = j
                continue
            }
            if let j = prefixed(l, i, e) { i = j; prev = 34; continue }
            if let r = l.strs.first(where: { starts($0.open, i) }) {
                let doc = l.name == "python" && wasStart && r.open.count == 3
                i = string(l, doc ? Str(String(decoding: r.open, as: UTF16.self), tok: .doc) : r, i, e)
                prev = 34
                continue
            }
            if l.name == "python", c == 34 || c == 39 {
                let triple = at(i + 1) == c && at(i + 2) == c
                let q = String(decoding: [c, c, c][0..<(triple ? 3 : 1)], as: UTF16.self)
                i = string(l, Str(q, multi: triple, tok: wasStart && triple ? .doc : .string), i, e)
                prev = 34
                continue
            }
            if l.chars && c == 39 {
                if l.lifetime, Lexer.alpha(at(i + 1)), at(i + 2) != 39 {
                    let j = ident(i + 1, e)
                    if at(j) != 39 { put(i, j, .attr); i = j; continue }
                }
                if l.prime, i > s, Lexer.alpha(u[i - 1]) || Lexer.digit(u[i - 1]) || u[i - 1] == 39 { i += 1; continue }
                var j = i + 1
                if at(j) == 92 { j = escape(j, e) } else { j += 1 }
                if at(j) == 39 {
                    put(i, j + 1, .number)
                    i = j + 1
                    prev = 34
                    continue
                }
                if l.prime { let k = ident(i + 1, e); put(i, k, .type); i = k; continue }
            }
            if Lexer.digit(c) || (c == 46 && Lexer.digit(at(i + 1)) && !Lexer.alpha(prev) && prev != 41) {
                if i > s, Lexer.alpha(u[i - 1]) { i += 1; continue }
                let j = number(i, e)
                put(i, j, .number)
                i = j
                prev = 48
                continue
            }
            if c == 64 && l.at != .plain && (Lexer.alpha(at(i + 1)) || at(i + 1) == 64 && l.name == "ruby") {
                var j = ident(i + 1 + (at(i + 1) == 64 ? 1 : 0), e)
                if l.name == "python" || l.name == "java" || l.name == "kotlin" || l.name == "ts" || l.name == "tsx" {
                    while at(j) == 46 && Lexer.alpha(at(j + 1)) { j = ident(j + 1, e) }
                }
                if l.name == "objc" && at(i + 1) == 34 { i = string(l, Str("\""), i + 1, e); continue }
                put(i, j, l.at)
                if l.name == "elixir", ["doc", "moduledoc", "typedoc"].contains(word(i + 1, j)) {
                    let k = skipSpace(j, e)
                    if starts("\"\"\"", k) { i = string(l, Str("\"\"\"", multi: true, tok: .doc), k, e); continue }
                    if at(k) == 34 { i = string(l, Str("\"", tok: .doc), k, e); continue }
                }
                i = j
                continue
            }
            if c == 64 && l.name == "objc" && at(i + 1) == 34 { i = string(l, Str("\""), i + 1, e); put(i - 1, i, .string); continue }
            if c == 35 && l.hashAttr && (at(i + 1) == 91 || at(i + 1) == 33 && at(i + 2) == 91) {
                let j = match(i + (at(i + 1) == 33 ? 2 : 1), e, 91, 93)
                put(i, min(e, j + 1), .attr)
                i = min(e, j + 1)
                continue
            }
            if c == 91 && at(i + 1) == 91 && (l.name == "cpp" || l.name == "objc") {
                let j = match(i, e, 91, 93)
                put(i, min(e, j + 1), .attr)
                i = min(e, j + 1)
                continue
            }
            if c == 91 && wasStart && l.name == "csharp" {
                let j = match(i, e, 91, 93)
                put(i, min(e, j + 1), .attr)
                i = min(e, j + 1)
                continue
            }
            if c == 35 && l.hashWord && Lexer.alpha(at(i + 1)) {
                let j = ident(i + 1, e)
                put(i, j, .preproc)
                i = j
                continue
            }
            if c == 36 && l.dollar {
                if at(i + 1) == 123 || at(i + 1) == 40 && l.name != "php" {
                    let (o, cl): (UInt16, UInt16) = at(i + 1) == 123 ? (123, 125) : (40, 41)
                    let m = match(i + 1, e, o, cl)
                    put(i, i + 2, .variable)
                    code(l, i + 2, m)
                    put(m, min(e, m + 1), .variable)
                    i = min(e, m + 1)
                    continue
                }
                if l.name == "shell" && at(i + 1) == 39 { i = string(l, Str("'"), i + 1, e); put(i - 1, i, .string); continue }
                var j = i + 1
                if Lexer.alpha(at(j)) { j = ident(j, e) } else if Lexer.digit(at(j)) || "@#?*!$-_".utf16.contains(at(j)) { j += 1 }
                put(i, j, .variable)
                i = max(j, i + 1)
                continue
            }
            if l.atom && c == 58 && Lexer.alpha(at(i + 1)) && prev != 58 && !(i > s && (Lexer.alpha(u[i - 1]) || Lexer.digit(u[i - 1]))) {
                let j = ident(i + 1, e, l.suffix)
                put(i, j, .constant)
                i = j
                continue
            }
            if l.regex && c == 47 && at(i + 1) != 47 && at(i + 1) != 42 && regexOK(prev, prevWord) {
                if let j = regex(i, e) {
                    put(i, j, .string)
                    i = j
                    prev = 34
                    continue
                }
            }
            if l.jsx && c == 60 && (Lexer.alpha(at(i + 1)) || at(i + 1) == 62) && regexOK(prev, prevWord) {
                i = jsx(l, i, e)
                prev = 41
                continue
            }
            if l.name == "typstc" && c == 91 {
                let m = match(i, e, 91, 93)
                put(i, i + 1, .punct)
                typst(i + 1, m)
                put(m, min(e, m + 1), .punct)
                i = min(e, m + 1)
                continue
            }
            if pending != nil && c == 40 && l.name == "go" && prevWord == "func" {
                let m = match(i, e, 40, 41)
                code(l, i + 1, m)
                i = min(e, m + 1)
                continue
            }
            if Lexer.alpha(c) || l.extra.contains(c) && (c != 45 || l.lisp) && c != 46 || (l.extra.contains(c) && c == 36) {
                var j = ident(i, e, l.extra)
                if l.prime { while at(j) == 39 { j += 1 } }
                if !l.suffix.isEmpty, l.suffix.contains(at(j)), at(j + 1) != 61 { j += 1 }
                if j == i { i += 1; continue }
                let w = word(i, j)
                let key = l.ci ? w.lowercased() : w
                var t: Tok = .plain
                let nx = at(j)
                if l.atom, nx == 58, at(j + 1) != 58, l.name != "ruby" || at(j + 1) == 32 {
                    t = .constant
                    put(i, j + 1, t)
                    i = j + 1
                    prev = 0
                    continue
                }
                if let p = pending, l.kw.contains(key), nx == 40 || nx == 60, !l.declKw.contains(key), !l.typeKw.contains(key) {
                    t = p
                    pending = nil
                } else if l.kw.contains(key) {
                    t = .keyword
                    if l.declKw.contains(key) { pending = .decl } else if l.typeKw.contains(key) { pending = .typeDecl } else if !l.keep.contains(key) { pending = nil }
                    if l.lisp && prev != 40 { t = .plain }
                } else if let p = pending {
                    t = p
                    pending = nil
                } else if l.consts.contains(key) {
                    t = .keyword
                } else if l.values.contains(w) {
                    t = .constant
                } else if l.types.contains(w) {
                    t = .type
                } else if l.macro && nx == 33 && at(j + 1) != 61 {
                    put(i, j + 1, .preproc)
                    i = j + 1
                    continue
                } else if l.lisp {
                    t = prev == 40 ? .function : (w.hasPrefix(":") ? .constant : .plain)
                } else if nx == 40 || (l.name == "swift" || l.name == "kotlin") && nx == 123 && prev == 46 {
                    t = .function
                } else if l.builtins.contains(w) {
                    t = .function
                } else if l.name == "shell" || l.name == "fish" {
                    if nx == 61 && (prev == 0 || prev == 59 || wasStart) { t = .variable }
                    else if wasStart || prev == 124 || prev == 59 || prev == 38 || prev == 40 { t = .function }
                } else if l.name == "haskell" && wasStart && at(skipSpace(j, e)) == 58 && at(skipSpace(j, e) + 1) == 58 {
                    t = .decl
                } else if l.upper, Lexer.upper(u[i]) {
                    var caps = j - i > 1
                    for k in i..<j where u[k] >= 97 && u[k] <= 122 { caps = false; break }
                    t = caps ? .constant : .type
                }
                if l.name == "python" || l.name == "ruby", j - i >= 1, at(j) == 34 || at(j) == 39, j - i <= 2, "rRbBfFuU".utf16.contains(u[i]) {
                    let q = at(j)
                    let triple = at(j + 1) == q && at(j + 2) == q
                    let fmt = w.lowercased().contains("f")
                    let raw = w.lowercased().contains("r")
                    let qs = String(decoding: Array(repeating: q, count: triple ? 3 : 1), as: UTF16.self)
                    i = string(l, Str(qs, multi: triple, interp: fmt ? "{" : nil), i, e, skip: j - i, raw: raw)
                    prev = 34
                    continue
                }
                put(i, j, t)
                prevWord = w
                prev = 97
                i = j
                continue
            }
            if "{}[]();,.".utf16.contains(c) {
                put(i, i + 1, .punct)
                if c == 59 || c == 123 || c == 125 { pending = nil }
            } else if c == 61 && at(i + 1) != 61 {
                pending = nil
            }
            prev = c
            prevWord = ""
            i += 1
        }
    }

    func regexOK(_ prev: UInt16, _ word: String) -> Bool {
        if prev == 0 { return true }
        if prev == 97 { return ["return", "typeof", "case", "do", "else", "in", "of", "yield", "await", "when", "if", "unless", "and", "or", "not"].contains(word) }
        return "(,=:[!&|?{};+-*%<>~^".utf16.contains(prev)
    }

    func regex(_ i: Int, _ e: Int) -> Int? {
        var j = i + 1, cls = false
        while j < e {
            let c = u[j]
            if c == 10 { return nil }
            if c == 92 { j += 2; continue }
            if c == 91 { cls = true } else if c == 93 { cls = false } else if c == 47 && !cls { break }
            j += 1
        }
        guard j < e else { return nil }
        j += 1
        while j < e && Lexer.alpha(u[j]) { j += 1 }
        return j
    }

    func prefixed(_ l: Lang, _ i: Int, _ e: Int) -> Int? {
        let c = u[i]
        switch l.name {
        case "swift":
            if c == 35 {
                var h = 0
                while at(i + h) == 35 { h += 1 }
                if at(i + h) == 34 {
                    let triple = starts("\"\"\"", i + h)
                    let r = Str(triple ? "\"\"\"" : "\"", multi: triple, interp: "\\(")
                    return string(l, r, i, e, skip: h, hashes: h, raw: true)
                }
                if at(i + h) == 47 {
                    var j = i + h + 1
                    while j < e && !(u[j] == 47 && at(j + 1) == 35) { j += 1 }
                    put(i, min(e, j + 1 + h), .string)
                    return min(e, j + 1 + h)
                }
                if h > 1 { return min(e, i + h - 1) }
            }
        case "rust":
            if c == 114 || c == 98 || c == 99 {
                var k = i + 1
                if c == 98 && at(k) == 114 { k += 1 }
                if c == 98 && at(k) == 39 {
                    var j = k + 1
                    if at(j) == 92 { j = escape(j, e) } else { j += 1 }
                    if at(j) == 39 { put(i, j + 1, .number); return j + 1 }
                    return nil
                }
                var h = 0
                while at(k + h) == 35 { h += 1 }
                if at(k + h) == 34 && (i == 0 || !Lexer.alpha(u[i - 1])) {
                    return string(nil, Str("\"", multi: true), i, e, skip: k + h - i, hashes: h, raw: u[k - 1] == 114 || h > 0)
                }
            }
        case "cpp", "c", "objc":
            if (c == 82 || c == 76 || c == 117 || c == 85) && (i == 0 || !Lexer.alpha(u[i - 1])) {
                var k = i
                while k < i + 3 && Lexer.alpha(at(k)) && at(k) != 82 { k += 1 }
                if at(k) == 82 && at(k + 1) == 34 {
                    var d = k + 2
                    while d < e && u[d] != 40 && u[d] != 10 { d += 1 }
                    let delim = [41] + Array(u[(k + 2)..<d]) + [34]
                    var j = d
                    while j < e && !starts(delim, j) { j += 1 }
                    put(i, min(e, j + delim.count), .string)
                    return min(e, j + delim.count)
                }
                if k > i && at(k) == 34 { return string(l, Str("\""), i, e, skip: k - i) }
            }
        case "csharp":
            if c == 64 || c == 36 {
                var k = i
                var interp = false, verb = false
                while at(k) == 64 || at(k) == 36 { if at(k) == 36 { interp = true } else { verb = true }; k += 1 }
                if at(k) == 34 && k > i {
                    if starts("\"\"\"", k) { return string(l, Str("\"\"\"", esc: false, multi: true, interp: interp ? "{" : nil), i, e, skip: k - i) }
                    return string(l, Str("\"", esc: !verb, multi: verb, interp: interp ? "{" : nil), i, e, skip: k - i)
                }
                if k > i + 1 { return min(e, k - 1) }
            }
        case "dart":
            if c == 114, at(i + 1) == 34 || at(i + 1) == 39, i == 0 || !Lexer.alpha(u[i - 1]) {
                return string(nil, Str(String(UnicodeScalar(at(i + 1))!)), i, e, skip: 1, raw: true)
            }
        case "lua":
            if let j = luaLong(i, e) { put(i, j, .string); return j }
        case "shell", "fish":
            if c == 60 && at(i + 1) == 60 && at(i + 2) != 60 {
                var k = i + 2
                if at(k) == 45 || at(k) == 126 { k += 1 }
                k = skipSpace(k, e)
                let quoted = at(k) == 39 || at(k) == 34
                if quoted { k += 1 }
                let a = k
                k = ident(k, e)
                guard k > a else { return nil }
                let tag = Array(u[a..<k])
                if quoted { k += 1 }
                put(i, k, .keyword)
                var j = eol(k, e)
                let body = j
                while j < e {
                    let ls = j + 1
                    let t = skipSpace(ls, e)
                    if starts(tag, t) && (t + tag.count >= e || u[t + tag.count] == 10) {
                        put(body, t, .string)
                        put(t, t + tag.count, .keyword)
                        return t + tag.count
                    }
                    j = eol(ls, e)
                }
                put(body, e, .string)
                return e
            }
            if c == 96 {
                let j = string(l, Str("`", multi: true, interp: "$"), i, e)
                return j
            }
        case "zig":
            if c == 92 && at(i + 1) == 92 {
                let j = eol(i, e)
                put(i, j, .string)
                return j
            }
        default: break
        }
        return nil
    }

    func jsx(_ l: Lang, _ i: Int, _ e: Int) -> Int {
        depth += 1
        defer { depth -= 1 }
        guard depth < 64 else { return e }
        put(i, i + 1, .punct)
        var j = i + 1
        let ns = j
        while j < e && (Lexer.alpha(u[j]) || Lexer.digit(u[j]) || u[j] == 46 || u[j] == 45 || u[j] == 58) { j += 1 }
        put(ns, j, Lexer.upper(at(ns)) ? .type : .tag)
        while j < e {
            let c = u[j]
            if c == 47 && at(j + 1) == 62 { put(j, j + 2, .punct); return j + 2 }
            if c == 62 { put(j, j + 1, .punct); j += 1; break }
            if c == 123 { let m = match(j, e, 123, 125); code(l, j + 1, m); j = min(e, m + 1); continue }
            if c == 34 || c == 39 {
                var k = j + 1
                while k < e && u[k] != c { k += 1 }
                put(j, min(e, k + 1), .string)
                j = min(e, k + 1)
                continue
            }
            if Lexer.alpha(c) {
                let k = ident(j, e, [45, 58])
                put(j, k, .attr)
                j = k
                continue
            }
            j += 1
        }
        while j < e {
            let c = u[j]
            if c == 123 { let m = match(j, e, 123, 125); code(l, j + 1, m); j = min(e, m + 1); continue }
            if c == 60 {
                if at(j + 1) == 47 {
                    var k = j + 2
                    while k < e && u[k] != 62 { k += 1 }
                    put(j, j + 2, .punct)
                    put(j + 2, k, Lexer.upper(at(j + 2)) ? .type : .tag)
                    put(k, min(e, k + 1), .punct)
                    return min(e, k + 1)
                }
                if Lexer.alpha(at(j + 1)) || at(j + 1) == 62 { j = jsx(l, j, e); continue }
            }
            j += 1
        }
        return e
    }

    func urlEnd(_ i: Int, _ e: Int) -> Int {
        var j = i
        while j < e && !Lexer.space(u[j]) && u[j] != 10 && u[j] != 34 && u[j] != 62 && u[j] != 41 { j += 1 }
        return j
    }

    func urls(_ s: Int, _ e: Int) {
        var i = s
        while i < e {
            if u[i] == 104 && (starts("https://", i) || starts("http://", i)) && (i == s || !Lexer.alpha(u[i - 1])) {
                let j = urlEnd(i, e)
                put(i, j, .url)
                i = j
                continue
            }
            i += 1
        }
    }

    // MARK: data formats

    func json(_ s: Int, _ e: Int) {
        var i = s
        while i < e {
            let c = u[i]
            if c == 34 {
                var j = i + 1
                while j < e && u[j] != 34 && u[j] != 10 { if u[j] == 92 { j += 1 }; j += 1 }
                j = min(e, j + 1)
                var k = j
                while k < e && (Lexer.space(u[k]) || u[k] == 10) { k += 1 }
                if at(k) == 58 { put(i, j, .decl) } else { _ = string(nil, Str("\""), i, e) }
                i = j
                continue
            }
            if c == 47 && (at(i + 1) == 47 || at(i + 1) == 42) {
                let j = at(i + 1) == 47 ? eol(i, e) : { var k = i + 2; while k < e && !starts("*/", k) { k += 1 }; return min(e, k + 2) }()
                commentBody(i, j, .comment)
                i = j
                continue
            }
            if Lexer.digit(c) || c == 45 && Lexer.digit(at(i + 1)) {
                let j = number(c == 45 ? i + 1 : i, e)
                put(i, j, .number)
                i = j
                continue
            }
            if Lexer.alpha(c) {
                let j = ident(i, e)
                if ["true", "false", "null", "NaN", "Infinity"].contains(word(i, j)) { put(i, j, .keyword) }
                i = j
                continue
            }
            if "{}[],:".utf16.contains(c) { put(i, i + 1, .punct) }
            i += 1
        }
    }

    func scalar(_ a: Int, _ b: Int) {
        var e = b
        while e > a && Lexer.space(u[e - 1]) { e -= 1 }
        guard e > a else { return }
        let w = word(a, e)
        let lw = w.lowercased()
        if ["true", "false", "yes", "no", "on", "off", "null", "~", "nil", "none"].contains(lw) { put(a, e, .keyword); return }
        if Lexer.digit(u[a]) || (u[a] == 45 || u[a] == 43 || u[a] == 46) && Lexer.digit(at(a + 1)) {
            var ok = true
            for k in a..<e where !(Lexer.hex(u[k]) || "-+.:_xXoOT Z".utf16.contains(u[k])) { ok = false; break }
            if ok { put(a, e, .number); return }
        }
        urls(a, e)
    }

    func yamlValue(_ a: Int, _ b: Int) {
        var i = a
        var start = -1
        func flush(_ k: Int) { if start >= 0 { scalar(start, k); start = -1 } }
        while i < b {
            let c = u[i]
            if c == 35 && (i == a || Lexer.space(u[i - 1])) { flush(i); commentBody(i, b, .comment); return }
            if start < 0 && (c == 34 || c == 39) {
                let j = string(nil, Str(c == 34 ? "\"" : "'", esc: c == 34), i, b)
                i = j
                continue
            }
            if start < 0 && (c == 38 || c == 42) && Lexer.alpha(at(i + 1)) {
                let j = ident(i + 1, b, [45, 46])
                put(i, j, .attr)
                i = j
                continue
            }
            if start < 0 && c == 33 {
                var j = i + 1
                while j < b && !Lexer.space(u[j]) { j += 1 }
                put(i, j, .keyword)
                i = j
                continue
            }
            if "[]{},".utf16.contains(c) { flush(i); put(i, i + 1, .punct); i += 1; continue }
            if c == 58 && (at(i + 1) == 32 || i + 1 == b) && start >= 0 {
                put(start, i, .decl)
                start = -1
                put(i, i + 1, .punct)
                i += 1
                continue
            }
            if start < 0 && !Lexer.space(c) { start = i }
            i += 1
        }
        flush(b)
    }

    func yaml(_ s: Int, _ e: Int) {
        var i = s
        var block = -1
        while i < e {
            let le = eol(i, e)
            var t = skipSpace(i, le)
            let indent = t - i
            if block >= 0 {
                if t == le || indent > block { put(i, le, .string); i = le + 1; continue }
                block = -1
            }
            if t == le { i = le + 1; continue }
            if at(t) == 35 { commentBody(t, le, .comment); i = le + 1; continue }
            if indent == 0 && (starts("---", t) || starts("...", t) || at(t) == 37) { put(t, le, .preproc); i = le + 1; continue }
            while at(t) == 45 && (at(t + 1) == 32 || t + 1 == le) { put(t, t + 1, .keyword); t = skipSpace(t + 1, le) }
            var k = t
            if at(k) == 34 || at(k) == 39 {
                let q = at(k)
                k += 1
                while k < le && u[k] != q { k += 1 }
                k += 1
            } else {
                while k < le && !(u[k] == 58 && (k + 1 == le || Lexer.space(at(k + 1)))) && !(u[k] == 35 && Lexer.space(at(k - 1))) { k += 1 }
            }
            var v = t
            if at(k) == 58 && (k + 1 == le || Lexer.space(at(k + 1))) && at(t) != 123 && at(t) != 91 {
                put(t, k, .decl)
                put(k, k + 1, .punct)
                v = k + 1
            }
            let vs = skipSpace(v, le)
            if at(vs) == 124 || at(vs) == 62 {
                var q = vs + 1
                while q < le && "+-0123456789".utf16.contains(u[q]) { q += 1 }
                if q == le || Lexer.space(at(q)) || at(skipSpace(q, le)) == 35 {
                    put(vs, q, .keyword)
                    if q < le { yamlValue(q, le) }
                    block = indent
                    i = le + 1
                    continue
                }
            }
            yamlValue(v, le)
            i = le + 1
        }
    }

    func value(_ a: Int, _ b: Int, interp: Bool) {
        var i = a
        while i < b {
            let c = u[i]
            if c == 35 && (i == a || Lexer.space(u[i - 1])) { commentBody(i, eol(i, b), .comment); i = eol(i, b); continue }
            if starts("\"\"\"", i) { i = string(nil, Str("\"\"\"", multi: true), i, b); continue }
            if starts("'''", i) { i = string(nil, Str("'''", esc: false, multi: true), i, b); continue }
            if c == 34 {
                if interp, let env = Syntax.langs["shell"] { i = string(env, Str("\"", interp: "$"), i, b) } else { i = string(nil, Str("\""), i, b) }
                continue
            }
            if c == 39 { i = string(nil, Str("'", esc: false), i, b); continue }
            if c == 36 && interp && (at(i + 1) == 123 || Lexer.alpha(at(i + 1))) {
                let j = at(i + 1) == 123 ? min(b, match(i + 1, b, 123, 125) + 1) : ident(i + 1, b)
                put(i, j, .variable)
                i = j
                continue
            }
            if Lexer.digit(c) || (c == 45 || c == 43) && Lexer.digit(at(i + 1)) {
                var j = i + 1
                while j < b && (Lexer.hex(u[j]) || "-:._+TZxob".utf16.contains(u[j])) { j += 1 }
                put(i, j, .number)
                i = j
                continue
            }
            if Lexer.alpha(c) {
                let j = ident(i, b, [45])
                let w = word(i, j)
                if ["true", "false", "yes", "no", "on", "off", "null", "inf", "nan"].contains(w.lowercased()) { put(i, j, .keyword) }
                else if at(skipSpace(j, b)) == 61 { put(i, j, .decl) }
                else if (w == "https" || w == "http") && starts("://", j) {
                    let end = urlEnd(j, b)
                    put(i, end, .url)
                    i = end
                    continue
                }
                i = j
                continue
            }
            if "[]{},=".utf16.contains(c) { put(i, i + 1, .punct) }
            i += 1
        }
    }

    func toml(_ s: Int, _ e: Int) {
        var i = s
        while i < e {
            let le = eol(i, e)
            let t = skipSpace(i, le)
            if at(t) == 35 { commentBody(t, le, .comment); i = le + 1; continue }
            if at(t) == 91 {
                var k = t
                while k < le && u[k] != 35 { k += 1 }
                var end = k
                while end > t && Lexer.space(u[end - 1]) { end -= 1 }
                put(t, end, .typeDecl)
                if k < le { commentBody(k, le, .comment) }
                i = le + 1
                continue
            }
            var k = t
            while k < le && u[k] != 61 {
                if u[k] == 34 || u[k] == 39 { let q = u[k]; k += 1; while k < le && u[k] != q { k += 1 } }
                k += 1
            }
            if k < le {
                var ke = k
                while ke > t && Lexer.space(u[ke - 1]) { ke -= 1 }
                put(t, ke, .decl)
                put(k, k + 1, .punct)
                var end = le
                let vs = skipSpace(k + 1, le)
                if starts("\"\"\"", vs) || starts("'''", vs) || at(vs) == 91 {
                    let close: [UInt16] = at(vs) == 91 ? [] : Array(u[vs..<(vs + 3)])
                    if !close.isEmpty {
                        var j = vs + 3
                        while j < e && !starts(close, j) { j += 1 }
                        end = max(le, min(e, j + 3))
                    } else {
                        end = max(le, min(e, match(vs, e, 91, 93) + 1))
                        end = eol(end, e)
                    }
                }
                value(k + 1, end, interp: false)
                i = end + 1
                continue
            }
            i = le + 1
        }
    }

    func ini(_ s: Int, _ e: Int) {
        var i = s
        while i < e {
            let le = eol(i, e)
            let t = skipSpace(i, le)
            let c = at(t)
            if t < le && (c == 35 || c == 59) { commentBody(t, le, .comment); i = le + 1; continue }
            if c == 91 {
                let m = match(t, le, 91, 93)
                put(t, min(le, m + 1), .typeDecl)
                i = le + 1
                continue
            }
            var k = t
            while k < le && u[k] != 61 && u[k] != 58 { k += 1 }
            if k < le && k > t {
                var ke = k
                while ke > t && Lexer.space(u[ke - 1]) { ke -= 1 }
                put(t, ke, .decl)
                put(k, k + 1, .punct)
                value(k + 1, le, interp: true)
            } else if t < le {
                urls(t, le)
            }
            i = le + 1
        }
    }

    func env(_ s: Int, _ e: Int) {
        var i = s
        while i < e {
            let le = eol(i, e)
            var t = skipSpace(i, le)
            if at(t) == 35 { commentBody(t, le, .comment); i = le + 1; continue }
            if starts("export ", t) { put(t, t + 6, .keyword); t = skipSpace(t + 7, le) }
            var k = t
            while k < le && u[k] != 61 { k += 1 }
            if k < le {
                put(t, k, .decl)
                put(k, k + 1, .punct)
                value(k + 1, le, interp: true)
            }
            i = le + 1
        }
    }

    func csv(_ s: Int, _ e: Int) {
        let sep: UInt16 = {
            var counts: [UInt16: Int] = [44: 0, 9: 0, 59: 0, 124: 0]
            var k = s
            while k < min(e, s + 2000) && u[k] != 10 { if counts[u[k]] != nil { counts[u[k]]! += 1 }; k += 1 }
            return counts.max { $0.value < $1.value }?.key ?? 44
        }()
        var i = s, col = 0, start = s, quoted = false
        let kinds: [Tok] = [.decl, .keyword, .constant, .attr, .type, .string]
        while i <= e {
            let c = i < e ? u[i] : 10
            if c == 34 { quoted.toggle() }
            if !quoted && (c == sep || c == 10) {
                put(start, i, kinds[col % kinds.count])
                if c == sep { put(i, i + 1, .punct) }
                col = c == 10 ? 0 : col + 1
                start = i + 1
            }
            i += 1
        }
    }

    // MARK: markup

    func markup(_ s: Int, _ e: Int, html: Bool) {
        var i = s
        var lastTag = ""
        while i < e {
            let c = u[i]
            if c == 60 {
                if starts("<!--", i) {
                    var j = i + 4
                    while j < e && !starts("-->", j) { j += 1 }
                    commentBody(i, min(e, j + 3), .comment)
                    i = min(e, j + 3)
                    continue
                }
                if starts("<![CDATA[", i) {
                    var j = i + 9
                    while j < e && !starts("]]>", j) { j += 1 }
                    put(i, i + 9, .preproc)
                    put(i + 9, j, .string)
                    put(j, min(e, j + 3), .preproc)
                    i = min(e, j + 3)
                    continue
                }
                if at(i + 1) == 63 || at(i + 1) == 33 {
                    let close: [UInt16] = at(i + 1) == 63 ? [63, 62] : [62]
                    var j = i + 2
                    while j < e && !starts(close, j) { j += 1 }
                    if at(i + 1) == 63, starts("<?php", i), let php = Syntax.langs["php"] {
                        put(i, i + 5, .preproc)
                        code(php, i + 5, j)
                        put(j, min(e, j + 2), .preproc)
                    } else {
                        put(i, min(e, j + close.count), .preproc)
                    }
                    i = min(e, j + close.count)
                    continue
                }
                var j = i + 1
                let closing = at(j) == 47
                if closing { j += 1 }
                guard Lexer.alpha(at(j)) else { i += 1; continue }
                put(i, j, .punct)
                let ns = j
                j = ident(j, e, [45, 58, 46])
                put(ns, j, .tag)
                let tag = word(ns, j).lowercased()
                while j < e && u[j] != 62 {
                    let d = u[j]
                    if d == 34 || d == 39 {
                        var k = j + 1
                        while k < e && u[k] != d { k += 1 }
                        put(j, min(e, k + 1), .string)
                        entities(j, k)
                        j = min(e, k + 1)
                        continue
                    }
                    if Lexer.alpha(d) {
                        let k = ident(j, e, [45, 58, 46])
                        put(j, k, .attr)
                        j = k
                        continue
                    }
                    if d == 47 || d == 61 { put(j, j + 1, .punct) }
                    j += 1
                }
                put(j, min(e, j + 1), .punct)
                i = min(e, j + 1)
                lastTag = closing ? "" : tag
                if html && !closing && (tag == "script" || tag == "style") {
                    var k = i
                    let end = Array("</\(tag)".utf16)
                    while k < e && !(u[k] == 60 && at(k + 1) == 47 && word(k, min(e, k + end.count)).lowercased() == "</\(tag)") { k += 1 }
                    run(tag == "style" ? "css" : "js", i, k)
                    i = k
                }
                continue
            }
            if c == 38 {
                var j = i + 1
                while j < e && j < i + 10 && (Lexer.alpha(u[j]) || Lexer.digit(u[j]) || u[j] == 35) { j += 1 }
                if at(j) == 59 { put(i, j + 1, .escape); i = j + 1; continue }
            }
            if lastTag == "key" && !Lexer.space(c) && c != 10 {
                var j = i
                while j < e && u[j] != 60 { j += 1 }
                put(i, j, .decl)
                lastTag = ""
                i = j
                continue
            }
            i += 1
        }
    }

    func entities(_ a: Int, _ b: Int) {
        var i = a
        while i < b {
            if u[i] == 38 {
                var j = i + 1
                while j < b && j < i + 10 && (Lexer.alpha(u[j]) || Lexer.digit(u[j]) || u[j] == 35) { j += 1 }
                if at(j) == 59 { put(i, j + 1, .escape); i = j + 1; continue }
            }
            i += 1
        }
    }

    // MARK: css

    func css(_ s: Int, _ e: Int) {
        var i = s, depth = 0, inValue = false, boundary = s
        while i < e {
            let c = u[i]
            if Lexer.space(c) || c == 10 { i += 1; continue }
            if c == 47 && at(i + 1) == 42 {
                var j = i + 2
                while j < e && !starts("*/", j) { j += 1 }
                commentBody(i, min(e, j + 2), .comment)
                i = min(e, j + 2)
                continue
            }
            if c == 47 && at(i + 1) == 47 && (i == s || u[i - 1] != 58) { let j = eol(i, e); commentBody(i, j, .comment); i = j; continue }
            if c == 34 || c == 39 { i = string(nil, Str(c == 34 ? "\"" : "'"), i, e); continue }
            if c == 123 { depth += 1; inValue = false; put(i, i + 1, .punct); i += 1; continue }
            if c == 125 { depth = max(0, depth - 1); inValue = false; put(i, i + 1, .punct); i += 1; continue }
            if c == 59 { inValue = false; put(i, i + 1, .punct); i += 1; continue }
            if c == 64 && Lexer.alpha(at(i + 1)) {
                let j = ident(i + 1, e, [45])
                put(i, j, .keyword)
                i = j
                continue
            }
            if c == 36 && Lexer.alpha(at(i + 1)) || c == 45 && at(i + 1) == 45 {
                let j = ident(i + 1, e, [45])
                put(i, j, .variable)
                if !inValue && at(skipSpace(j, e)) == 58 { inValue = true; put(skipSpace(j, e), skipSpace(j, e) + 1, .punct); i = skipSpace(j, e) + 1; continue }
                i = j
                continue
            }
            if c == 33 && starts("!important", i) { put(i, i + 10, .keyword); i += 10; continue }
            if !inValue && depth > 0 && boundary <= i {
                boundary = i
                while boundary < e && u[boundary] != 123 && u[boundary] != 59 && u[boundary] != 125 { boundary += 1 }
            }
            let selector = !inValue && (depth == 0 || at(boundary) == 123)
            if selector {
                if c == 46 || c == 35 {
                    let j = ident(i + 1, e, [45])
                    put(i, j, .typeDecl)
                    i = j
                    continue
                }
                if c == 58 {
                    var j = i + 1
                    if at(j) == 58 { j += 1 }
                    j = ident(j, e, [45])
                    put(i, j, .attr)
                    i = j
                    continue
                }
                if c == 91 { let m = match(i, e, 91, 93); put(i, min(e, m + 1), .attr); i = min(e, m + 1); continue }
                if c == 38 { put(i, i + 1, .keyword); i += 1; continue }
                if Lexer.alpha(c) {
                    let j = ident(i, e, [45])
                    put(i, j, .tag)
                    i = j
                    continue
                }
                if "(),>+~*".utf16.contains(c) { put(i, i + 1, .punct) }
                i += 1
                continue
            }
            if !inValue && Lexer.alpha(c) || c == 45 && Lexer.alpha(at(i + 1)) && !inValue {
                let j = ident(i, e, [45])
                let k = skipSpace(j, e)
                if at(k) == 58 {
                    put(i, j, .decl)
                    put(k, k + 1, .punct)
                    inValue = true
                    i = k + 1
                    continue
                }
                i = j
                continue
            }
            if c == 35 && Lexer.hex(at(i + 1)) {
                let j = ident(i + 1, e)
                put(i, j, .number)
                i = j
                continue
            }
            if Lexer.digit(c) || (c == 46 || c == 45) && Lexer.digit(at(i + 1)) {
                var j = i + 1
                while j < e && (Lexer.digit(u[j]) || u[j] == 46) { j += 1 }
                while j < e && (Lexer.alpha(u[j]) || u[j] == 37) { j += 1 }
                put(i, j, .number)
                i = j
                continue
            }
            if Lexer.alpha(c) || c == 45 {
                let j = ident(i, e, [45])
                if at(j) == 40 {
                    put(i, j, .function)
                    if word(i, j) == "url" { let m = match(j, e, 40, 41); put(j + 1, m, .url); i = min(e, m + 1); continue }
                }
                i = j
                continue
            }
            if "(),:".utf16.contains(c) { put(i, i + 1, .punct) }
            i += 1
        }
    }

    // MARK: prose

    func inline(_ a: Int, _ b: Int) {
        var i = a
        // Bound rescans on lines full of nested or unclosed brackets.
        var lookahead = (b - a) * 12, tags = true
        while i < b {
            let c = u[i]
            if c == 92 && i + 1 < b && !Lexer.alpha(u[i + 1]) { put(i, i + 2, .escape); i += 2; continue }
            if c == 96 {
                var k = i
                while k < b && u[k] == 96 { k += 1 }
                let ticks = k - i
                var j = k
                while j < b {
                    if u[j] == 96 {
                        var m = j
                        while m < b && u[m] == 96 { m += 1 }
                        if m - j == ticks { j = m; break }
                        j = m
                        continue
                    }
                    j += 1
                }
                put(i, j, .code)
                i = j
                continue
            }
            if (c == 42 || c == 95) && at(i + 1) == c && !Lexer.space(at(i + 2)) {
                var j = i + 2
                while j + 1 < b && !(u[j] == c && u[j + 1] == c) { j += 1 }
                if j + 1 < b { put(i, j + 2, .strong); i = j + 2; continue }
            }
            if (c == 42 || c == 95) && !Lexer.space(at(i + 1)) && at(i + 1) != c && (c == 42 || i == a || !Lexer.alpha(u[i - 1])) {
                var j = i + 1
                while j < b && u[j] != c { j += 1 }
                if j < b && j > i + 1 && (c == 42 || !Lexer.alpha(at(j + 1))) { put(i, j + 1, .emph); i = j + 1; continue }
            }
            if c == 126 && at(i + 1) == 126 {
                var j = i + 2
                while j + 1 < b && !(u[j] == 126 && u[j + 1] == 126) { j += 1 }
                put(i, min(b, j + 2), .comment)
                i = min(b, j + 2)
                continue
            }
            if lookahead > 0, c == 91 || c == 33 && at(i + 1) == 91 {
                let o = c == 33 ? i + 1 : i
                let m = match(o, b, 91, 93)
                lookahead -= m - o
                if m < b && at(m + 1) == 40 {
                    let p = match(m + 1, b, 40, 41)
                    put(i, o + 1, .punct)
                    put(o + 1, m, .typeDecl)
                    put(m, m + 2, .punct)
                    put(m + 2, p, .url)
                    put(p, min(b, p + 1), .punct)
                    i = min(b, p + 1)
                    continue
                }
                if m < b && at(m + 1) == 91 {
                    let p = match(m + 1, b, 91, 93)
                    put(o + 1, m, .typeDecl)
                    put(m + 1, min(b, p + 1), .attr)
                    i = min(b, p + 1)
                    continue
                }
            }
            if tags && c == 60 && (Lexer.alpha(at(i + 1)) || at(i + 1) == 47) {
                var j = i + 1
                while j < b && u[j] != 62 && u[j] != 10 { j += 1 }
                if j < b {
                    if starts("<http", i) { put(i, j + 1, .url) } else { markup(i, j + 1, html: true) }
                    i = j + 1
                    continue
                }
                tags = false
            }
            if c == 104 && (starts("https://", i) || starts("http://", i)) {
                var j = i
                while j < b && !Lexer.space(u[j]) && u[j] != 41 { j += 1 }
                put(i, j, .url)
                i = j
                continue
            }
            i += 1
        }
    }

    func markdown(_ s: Int, _ e: Int) {
        var i = s
        if starts("---\n", s) {
            var j = s + 4
            while j < e && !(u[j - 1] == 10 && starts("---", j)) { j = eol(j, e) + 1 }
            if j < e {
                put(s, s + 3, .preproc)
                yaml(s + 4, j)
                put(j, j + 3, .preproc)
                i = eol(j, e) + 1
            }
        }
        var fence: (UInt16, Int, String, Int)? = nil
        while i < e {
            let le = eol(i, e)
            let t = skipSpace(i, le)
            let c = at(t)
            if let f = fence {
                var k = t
                while k < le && u[k] == f.0 { k += 1 }
                if k - t >= f.1 && t - i < 4 && skipSpace(k, le) == le {
                    if let lang = Syntax.canonical(f.2) { run(lang, f.3, max(f.3, i - 1)) } else { put(f.3, i, .code) }
                    put(t, le, .punct)
                    fence = nil
                }
                i = le + 1
                continue
            }
            if (c == 96 || c == 126) && t - i < 4 {
                var k = t
                while k < le && u[k] == c { k += 1 }
                if k - t >= 3 {
                    let info = word(skipSpace(k, le), le).split(separator: " ").first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "{}.")) } ?? ""
                    put(t, k, .punct)
                    put(k, le, .attr)
                    fence = (c, k - t, info, min(e, le + 1))
                    i = le + 1
                    continue
                }
            }
            if c == 35 {
                var k = t
                while k < le && u[k] == 35 { k += 1 }
                if k - t <= 6 && (k == le || Lexer.space(u[k])) {
                    put(t, le, .heading)
                    inline(k, le)
                    i = le + 1
                    continue
                }
            }
            if (c == 45 || c == 42 || c == 95) {
                var k = t, count = 0
                while k < le && (u[k] == c || Lexer.space(u[k])) { if u[k] == c { count += 1 }; k += 1 }
                if k == le && count >= 3 { put(t, le, .punct); i = le + 1; continue }
            }
            if c == 61 && i > s {
                var k = t
                while k < le && u[k] == 61 { k += 1 }
                if skipSpace(k, le) == le { put(t, le, .heading); i = le + 1; continue }
            }
            var k = t
            while at(k) == 62 { put(k, k + 1, .comment); k = skipSpace(k + 1, le) }
            if (at(k) == 45 || at(k) == 42 || at(k) == 43) && Lexer.space(at(k + 1)) {
                put(k, k + 1, .keyword)
                k = skipSpace(k + 1, le)
                if at(k) == 91 && at(k + 2) == 93 { put(k, k + 3, .keyword); k += 3 }
            } else if Lexer.digit(at(k)) {
                var d = k
                while Lexer.digit(at(d)) { d += 1 }
                if (at(d) == 46 || at(d) == 41) && Lexer.space(at(d + 1)) { put(k, d + 1, .keyword); k = d + 1 }
            }
            if at(k) == 124 {
                var q = k
                while q < le {
                    if u[q] == 124 { put(q, q + 1, .punct) }
                    q += 1
                }
                var dash = true
                for z in k..<le where !"|-: ".utf16.contains(u[z]) { dash = false; break }
                if dash { put(k, le, .punct) }
            }
            if at(k) == 60 && Lexer.alpha(at(k + 1)) && k == t { markup(k, le, html: true); i = le + 1; continue }
            inline(k, le)
            i = le + 1
        }
        if let f = fence {
            if let lang = Syntax.canonical(f.2) { run(lang, f.3, e) } else { put(f.3, e, .code) }
        }
    }

    // MARK: line formats

    func diff(_ s: Int, _ e: Int) {
        var i = s
        while i < e {
            let le = eol(i, e)
            let c = at(i)
            if starts("diff ", i) || starts("index ", i) || starts("--- ", i) || starts("+++ ", i) || starts("new file", i) || starts("deleted file", i)
                || starts("similarity", i) || starts("rename ", i) || starts("Only in", i) {
                put(i, le, .meta)
            } else if c == 64 && at(i + 1) == 64 {
                var k = i + 2
                while k < le && !starts("@@", k) { k += 1 }
                put(i, min(le, k + 2), .hunk)
                put(min(le, k + 2), le, .comment)
            } else if c == 43 { put(i, min(e, le + 1), .add) }
            else if c == 45 { put(i, min(e, le + 1), .del) }
            else if c == 92 { put(i, le, .comment) }
            i = le + 1
        }
    }

    static let levels: [String: Tok] = [
        "ERROR": .error, "ERR": .error, "FATAL": .error, "CRITICAL": .error, "CRIT": .error, "PANIC": .error, "SEVERE": .error, "FAIL": .error,
        "FAILED": .error, "EMERG": .error, "ALERT": .error, "WARN": .warn, "WARNING": .warn, "INFO": .info, "NOTICE": .info, "DEBUG": .debug,
        "TRACE": .debug, "VERBOSE": .debug, "FINE": .debug, "E": .error, "W": .warn, "I": .info, "D": .debug, "V": .debug,
    ]

    func log(_ s: Int, _ e: Int) {
        var i = s
        while i < e {
            let le = eol(i, e)
            var j = i
            var first = true
            var lookahead = (le - i) * 12
            while j < le {
                let c = u[j]
                if Lexer.digit(c) {
                    var k = j
                    while k < le && (Lexer.digit(u[k]) || "-:.TZ+/,".utf16.contains(u[k]) || u[k] == 32 && Lexer.digit(at(k + 1)) && k - j <= 11) { k += 1 }
                    while k < le && (Lexer.hex(u[k]) || u[k] == 45 && Lexer.hex(at(k + 1))) && !(j > i && Lexer.alpha(u[j - 1])) { k += 1 }
                    let w = word(j, k)
                    let stamp = w.contains(":") && w.count >= 5 || w.filter({ $0 == "-" }).count == 2
                    put(j, k, stamp ? .comment : .number)
                    j = k
                    continue
                }
                if first, Lexer.upper(c), let mon = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"].first(where: { starts($0, j) }),
                   Lexer.space(at(j + mon.count)) {
                    var k = j + 4
                    while k < le && (Lexer.digit(u[k]) || u[k] == 58 || u[k] == 32) && k < j + 16 { k += 1 }
                    put(j, k, .comment)
                    j = k
                    continue
                }
                if Lexer.alpha(c) {
                    let k = ident(j, le, [46, 45])
                    let w = word(j, k)
                    if let t = Lexer.levels[w.uppercased()], w.count > 1 || at(j - 1) == 32 && at(k) == 32 || at(j - 1) == 91 || at(j - 1) == 47 {
                        if w == w.uppercased() || at(j - 1) == 91 || at(j - 1) == 61 { put(j, k, t) }
                    } else if at(k) == 61 && Lexer.alpha(at(j)) {
                        put(j, k, .decl)
                    } else if w == "Exception" || w.hasSuffix("Error") || w.hasSuffix("Exception") {
                        put(j, k, .error)
                    } else if (w == "http" || w == "https") && starts("://", k) {
                        var m = k
                        while m < le && !Lexer.space(u[m]) && u[m] != 34 { m += 1 }
                        put(j, m, .url)
                        j = m
                        continue
                    }
                    j = k
                    first = false
                    continue
                }
                if c == 34 { j = string(nil, Str("\""), j, le); continue }
                if c == 91 && lookahead > 0 {
                    let m = match(j, le, 91, 93)
                    lookahead -= m - j
                    if m < le {
                        let w = word(j + 1, m)
                        if let t = Lexer.levels[w.uppercased()] { put(j, m + 1, t) } else if Lexer.digit(at(j + 1)) { put(j, m + 1, .comment) } else { put(j, m + 1, .attr) }
                        j = m + 1
                        continue
                    }
                }
                if !Lexer.space(c) { first = false }
                j += 1
            }
            i = le + 1
        }
    }

    func make(_ s: Int, _ e: Int) {
        var i = s
        let shell = Syntax.langs["shell"]!
        while i < e {
            var le = eol(i, e)
            while le < e && le > i && u[le - 1] == 92 { le = eol(le + 1, e) }
            if at(i) == 9 {
                var t = i + 1
                while at(t) == 64 || at(t) == 45 { put(t, t + 1, .keyword); t += 1 }
                makeVars(t, le)
                code(shell, t, le)
                i = le + 1
                continue
            }
            let t = skipSpace(i, le)
            if at(t) == 35 { commentBody(t, le, .comment); i = le + 1; continue }
            var cut = t
            while cut < le && !(u[cut] == 35 && u[cut - 1] != 92) { cut += 1 }
            if cut < le { commentBody(cut, le, .comment); le = cut }
            let k = ident(t, le, [45, 46, 47, 37])
            let w = word(t, k)
            if ["include", "-include", "sinclude", "ifeq", "ifneq", "ifdef", "ifndef", "else", "endif", "define", "endef", "export", "override", "unexport", "vpath"].contains(w) {
                put(t, k, .keyword)
                makeVars(k, le)
                i = le + 1
                continue
            }
            var m = t
            while m < le && u[m] != 61 && u[m] != 58 && u[m] != 35 { m += 1 }
            if at(m) == 61 || (at(m) == 58 || at(m) == 63 || at(m) == 43 || at(m) == 33) && at(m + 1) == 61 && at(m) != 35 {
                var ke = m
                while ke > t && (Lexer.space(u[ke - 1]) || "?+!:".utf16.contains(u[ke - 1])) { ke -= 1 }
                put(t, ke, .decl)
                makeVars(m, le)
                urls(m, le)
            } else if at(m) == 58 && m > t {
                put(t, m, w.hasPrefix(".") ? .preproc : .typeDecl)
                put(m, m + 1, .punct)
                makeVars(m + 1, le)
            } else {
                makeVars(t, le)
            }
            i = le + 1
        }
    }

    func makeVars(_ a: Int, _ b: Int) {
        depth += 1
        defer { depth -= 1 }
        guard depth < 64 else { return }
        var i = a
        while i < b {
            if u[i] == 36 {
                if at(i + 1) == 40 || at(i + 1) == 123 {
                    let (o, c): (UInt16, UInt16) = at(i + 1) == 40 ? (40, 41) : (123, 125)
                    let m = match(i + 1, b, o, c)
                    let k = ident(i + 2, m, [45, 46])
                    if at(k) == 32 { put(i, k, .function); makeVars(k, m); put(m, min(b, m + 1), .function) } else { put(i, min(b, m + 1), .variable) }
                    i = min(b, m + 1)
                    continue
                }
                put(i, min(b, i + 2), .variable)
                i += 2
                continue
            }
            i += 1
        }
    }

    func docker(_ s: Int, _ e: Int) {
        var i = s
        let shell = Syntax.langs["shell"]!
        while i < e {
            var le = eol(i, e)
            let t = skipSpace(i, le)
            if at(t) == 35 {
                commentBody(t, le, starts("# syntax", t) || starts("# escape", t) || starts("# check", t) ? .preproc : .comment)
                i = le + 1
                continue
            }
            while le < e && le > i && u[le - 1] == 92 { le = eol(le + 1, e) }
            let k = ident(t, le)
            let w = word(t, k).uppercased()
            guard ["FROM", "RUN", "CMD", "LABEL", "EXPOSE", "ENV", "ADD", "COPY", "ENTRYPOINT", "VOLUME", "USER", "WORKDIR", "ARG", "ONBUILD", "STOPSIGNAL", "HEALTHCHECK", "SHELL", "MAINTAINER"].contains(w) else {
                code(shell, t, le)
                i = le + 1
                continue
            }
            put(t, k, .keyword)
            var j = skipSpace(k, le)
            while starts("--", j) {
                var q = j
                while q < le && !Lexer.space(u[q]) { q += 1 }
                put(j, q, .attr)
                j = skipSpace(q, le)
            }
            if ["RUN", "CMD", "ENTRYPOINT", "SHELL", "HEALTHCHECK", "ONBUILD"].contains(w) {
                if at(j) == 91 { json(j, le) } else { code(shell, j, le) }
            } else if w == "FROM" {
                var q = j
                while q < le {
                    let r = ident(q, le, [45, 46, 47, 58])
                    if r > q {
                        let x = word(q, r)
                        if x.uppercased() == "AS" { put(q, r, .keyword); let n = skipSpace(r, le); put(n, ident(n, le, [45, 46]), .typeDecl); break }
                        put(q, r, .type)
                        q = r
                    } else { q += 1 }
                }
                makeVars(j, le)
            } else {
                env(j, le)
            }
            i = le + 1
        }
    }

    func latex(_ s: Int, _ e: Int) {
        var i = s
        var math = false, mathStart = 0
        while i < e {
            let c = u[i]
            if c == 37 && (i == s || u[i - 1] != 92) { let j = eol(i, e); commentBody(i, j, .comment); i = j; continue }
            if c == 92 {
                if Lexer.alpha(at(i + 1)) {
                    var j = i + 1
                    while j < e && (Lexer.upper(u[j]) || u[j] >= 97 && u[j] <= 122 || u[j] == 64) { j += 1 }
                    if at(j) == 42 { j += 1 }
                    let w = word(i + 1, j)
                    put(i, j, ["begin", "end"].contains(w) ? .keyword : ["section", "subsection", "subsubsection", "chapter", "part", "paragraph", "title"].contains(w.replacingOccurrences(of: "*", with: "")) ? .keyword : .function)
                    if ["begin", "end"].contains(w) && at(j) == 123 {
                        let m = match(j, e, 123, 125)
                        put(j + 1, m, .typeDecl)
                        i = min(e, m + 1)
                        continue
                    }
                    if ["section", "subsection", "subsubsection", "chapter", "part", "title", "paragraph"].contains(w.replacingOccurrences(of: "*", with: "")) && at(j) == 123 {
                        let m = match(j, e, 123, 125)
                        put(j + 1, m, .heading)
                        i = min(e, m + 1)
                        continue
                    }
                    i = j
                    continue
                }
                if at(i + 1) == 40 || at(i + 1) == 91 { math = true; mathStart = i; i += 2; continue }
                if (at(i + 1) == 41 || at(i + 1) == 93) && math { put(mathStart, i + 2, .string); math = false; i += 2; continue }
                put(i, i + 2, .escape)
                i += 2
                continue
            }
            if c == 36 {
                let dbl = at(i + 1) == 36
                if math { put(mathStart, i + (dbl ? 2 : 1), .string); math = false } else { math = true; mathStart = i }
                i += dbl ? 2 : 1
                continue
            }
            if c == 64 && Lexer.alpha(at(i + 1)) && !math {
                let j = ident(i + 1, e)
                put(i, j, .keyword)
                if at(j) == 123 {
                    var k = j + 1
                    while k < e && u[k] != 44 && u[k] != 10 { k += 1 }
                    put(j + 1, k, .typeDecl)
                }
                i = j
                continue
            }
            if !math && Lexer.alpha(c) && (i == s || u[i - 1] == 10 || Lexer.space(u[i - 1])) && at(skipSpace(ident(i, e), e)) == 61 {
                let j = ident(i, e)
                put(i, j, .decl)
                i = j
                continue
            }
            if "{}[]".utf16.contains(c) && !math { put(i, i + 1, .punct) } else if c == 38 { put(i, i + 1, .keyword) }
            i += 1
        }
        if math { put(mathStart, e, .string) }
    }

    func typst(_ s: Int, _ e: Int) {
        depth += 1
        defer { depth -= 1 }
        guard depth < 64 else { return }
        var i = s
        var lineStart = true
        let codeLang = Syntax.langs["typstc"]!
        while i < e {
            let c = u[i]
            if c == 10 { lineStart = true; i += 1; continue }
            if Lexer.space(c) { i += 1; continue }
            let ls = lineStart
            lineStart = false
            if c == 47 && at(i + 1) == 47 { let j = eol(i, e); commentBody(i, j, .comment); i = j; continue }
            if c == 47 && at(i + 1) == 42 {
                var j = i + 2
                while j < e && !starts("*/", j) { j += 1 }
                commentBody(i, min(e, j + 2), .comment)
                i = min(e, j + 2)
                continue
            }
            if ls && c == 61 {
                let j = eol(i, e)
                put(i, j, .heading)
                i = j
                continue
            }
            if ls && (c == 45 || c == 43) && Lexer.space(at(i + 1)) { put(i, i + 1, .keyword); i += 1; continue }
            if c == 92 { put(i, min(e, i + 2), .escape); i += 2; continue }
            if c == 96 {
                if starts("```", i) {
                    let le = eol(i, e)
                    let lang = word(i + 3, le).trimmingCharacters(in: .whitespaces)
                    var j = le
                    while j < e && !starts("```", j) { j += 1 }
                    put(i, le, .punct)
                    if let l = Syntax.canonical(lang), !lang.isEmpty { run(l, le, j) } else { put(le, j, .code) }
                    put(j, min(e, j + 3), .punct)
                    i = min(e, j + 3)
                    continue
                }
                var j = i + 1
                while j < e && u[j] != 96 { j += 1 }
                put(i, min(e, j + 1), .code)
                i = min(e, j + 1)
                continue
            }
            if c == 36 {
                var j = i + 1
                while j < e && u[j] != 36 { if u[j] == 92 { j += 1 }; j += 1 }
                put(i, min(e, j + 1), .number)
                i = min(e, j + 1)
                continue
            }
            if c == 42 || c == 95 {
                var j = i + 1
                while j < e && u[j] != c && u[j] != 10 { j += 1 }
                if j < e && u[j] == c { put(i, j + 1, c == 42 ? .strong : .emph); i = j + 1; continue }
            }
            if c == 60 && Lexer.alpha(at(i + 1)) {
                var j = i + 1
                while j < e && (Lexer.alpha(u[j]) || Lexer.digit(u[j]) || u[j] == 45 || u[j] == 58 || u[j] == 46) { j += 1 }
                if at(j) == 62 { put(i, j + 1, .attr); i = j + 1; continue }
            }
            if c == 64 && Lexer.alpha(at(i + 1)) {
                let j = ident(i + 1, e, [45])
                put(i, j, .attr)
                i = j
                continue
            }
            if c == 35 {
                if at(i + 1) == 123 || at(i + 1) == 40 || at(i + 1) == 91 {
                    let (o, cl): (UInt16, UInt16) = at(i + 1) == 123 ? (123, 125) : at(i + 1) == 40 ? (40, 41) : (91, 93)
                    let m = match(i + 1, e, o, cl)
                    put(i, i + 2, .keyword)
                    if o == 91 { typst(i + 2, m) } else { code(codeLang, i + 2, m) }
                    put(m, min(e, m + 1), .keyword)
                    i = min(e, m + 1)
                    continue
                }
                if Lexer.alpha(at(i + 1)) {
                    var j = ident(i + 1, e, [45])
                    while at(j) == 46 && Lexer.alpha(at(j + 1)) { j = ident(j + 1, e, [45]) }
                    let w = word(i + 1, j)
                    if codeLang.kw.contains(w) || codeLang.consts.contains(w) {
                        put(i, j, .keyword)
                        var k = j
                        var depth = 0
                        while k < e {
                            let d = u[k]
                            if d == 40 || d == 91 || d == 123 { depth += 1 } else if d == 41 || d == 93 || d == 125 { if depth == 0 { break }; depth -= 1 }
                            if d == 10 && depth == 0 { break }
                            k += 1
                        }
                        code(codeLang, j, k)
                        i = k
                        continue
                    }
                    put(i, j, .function)
                    i = j
                    while i < e && (u[i] == 40 || u[i] == 91) {
                        if u[i] == 40 {
                            let m = match(i, e, 40, 41)
                            code(codeLang, i + 1, m)
                            i = min(e, m + 1)
                        } else {
                            let m = match(i, e, 91, 93)
                            put(i, i + 1, .punct)
                            typst(i + 1, m)
                            put(m, min(e, m + 1), .punct)
                            i = min(e, m + 1)
                        }
                    }
                    continue
                }
            }
            if c == 104 && (starts("https://", i) || starts("http://", i)) {
                var j = i
                while j < e && !Lexer.space(u[j]) && u[j] != 10 && u[j] != 41 && u[j] != 93 { j += 1 }
                put(i, j, .url)
                i = j
                continue
            }
            i += 1
        }
    }
}
