import Foundation
import Testing

/// What the Outline lists for each kind of file, as indented titles.
struct OutlineTests {
    private func outline(_ language: SyntaxLanguage, _ text: String) -> [String] {
        Outline.items(from: OutlineScanner.entries(in: text as NSString, language: language))
            .map { String(repeating: "  ", count: $0.depth) + $0.title }
    }

    // MARK: Items

    private func entry(_ title: String, line: Int, level: Int) -> OutlineEntry {
        OutlineEntry(title: title, kind: .heading, line: line, level: level)
    }

    private var headings: [OutlineItem] {
        Outline.items(from: [
            entry("One", line: 1, level: 1), entry("Deep", line: 3, level: 4), entry("Two", line: 5, level: 2),
            entry("Other", line: 9, level: 1), entry("Two", line: 11, level: 2), entry("Two", line: 13, level: 2),
        ])
    }

    @Test func nestsByLevelWithGaps() {
        #expect(headings.map(\.depth) == [0, 1, 1, 0, 1, 1])
        #expect(headings.map(\.hasChildren) == [true, false, false, true, false, false])
        #expect(Set(headings.map(\.id)).count == 6)
    }

    @Test func aDeeperHeadingFirstStaysAtTheTop() {
        let items = Outline.items(from: [entry("A", line: 1, level: 3), entry("B", line: 2, level: 1), entry("C", line: 3, level: 2)])
        #expect(items.map(\.depth) == [0, 0, 1])
    }

    @Test func idsStayWithTheItemWhenLinesMove() {
        let moved = Outline.items(from: [entry("New", line: 1, level: 1), entry("One", line: 4, level: 1), entry("Deep", line: 8, level: 2)])
        #expect(moved[2].id == headings[1].id)
    }

    @Test func collapsedItemsHideWhatIsInside() {
        let visible = Outline.visible(headings, collapsed: [headings[0].id])
        #expect(visible.map(\.title) == ["One", "Other", "Two", "Two"])
        #expect(Outline.visible(headings, collapsed: Set(headings.map(\.id))).map(\.title) == ["One", "Other"])
    }

    @Test func findsTheItemOfALine() {
        #expect(Outline.item(atLine: 6, in: headings)?.id == headings[2].id)
        #expect(Outline.item(atLine: 13, in: headings)?.id == headings[5].id)
        let visible = Outline.visible(headings, collapsed: [headings[0].id])
        #expect(Outline.item(atLine: 6, in: visible)?.title == "One")
        #expect(Outline.item(atLine: 1, in: Array(headings.dropFirst())) == nil)
    }

    @Test func linesCountEveryLineEnding() {
        let entries = OutlineScanner.entries(in: "a = 1\r\n\r\ndef f():\r  pass\n\ndef g(): pass" as NSString, language: .python)
        #expect(entries.map(\.line) == [3, 6])
    }

    // MARK: Languages with a word for each declaration

    @Test func swift() {
        #expect(outline(.swift, #"""
        import Foundation
        // MARK: - Models
        /// class Fake {
        final class Tree<T>: Base where T: Equatable {
            let text = "struct Quoted {"
            var count = 0 { didSet { print(count) } }
            var isEmpty: Bool { count == 0 }
            class func make() -> Tree { Tree() }
            init?(from value: T = { 1 }()) {
                func helper() {}
                let local: Int = 1
                self.init()
            }
            // MARK: Changing
            mutating func insert(_ value: T) async throws -> [T] { [] }
            static func == (a: Tree, b: Tree) -> Bool { true }
            enum Kind { case a }
            deinit {}
        }
        protocol Shape {
            func area() -> Double
            func name() -> String
        }
        extension Tree.Kind: Shape {
            subscript(i: Int) -> Int { 0 }
        }
        func top() {}
        """#) == [
            "Models", "Tree", "  isEmpty", "  make", "  init?", "    helper", "  Changing", "  insert", "  ==", "  Kind", "  deinit",
            "Shape", "  area", "  name", "Tree.Kind", "  subscript", "top",
        ])
    }

    @Test func javaScript() {
        #expect(outline(.javascript, #"""
        import x from 'y';
        export default class Store extends Base {
          #items = [];
          constructor(a, { b, c } = {}) { super(a); if (a) { go(b); } }
          static async load(url) { return fetch(url); }
          get size() { return 1 }
          handle = (event) => { this.x(event); }
        }
        function outer() {
          function inner() {}
          while (true) { inner(); }
        }
        export const add = (a, b) => a + b;
        const Card = memo(({ title }) => { return title });
        const old = function () {};
        const value = compute(3);
        const text = `function nope() {`;
        async function* items() {}
        """#) == [
            "Store", "  constructor", "  load", "  size", "  handle", "outer", "  inner", "add", "Card", "old", "items",
        ])
    }

    @Test func typeScript() {
        #expect(outline(.typescript, """
        export interface Shape<T> {
          area(): number;
          name: string
        }
        type Size = { width: number };
        export const enum Mode { A }
        declare module Things { function f(x: number): void; }
        abstract class Box<T> implements Shape<T> {
          private readonly map: Map<string, T> = new Map();
          constructor(private x: number) {}
          abstract area(): number;
          public get<K extends string>(key: K): T | undefined { return this.map.get(key); }
        }
        """) == ["Shape", "  area", "Size", "Mode", "Things", "  f", "Box", "  constructor", "  area", "  get"])
    }

    @Test func go() {
        #expect(outline(.go, """
        package main
        type Tree[T any] struct { left *Tree[T] }
        type (
        \tNode struct { x int }
        \tVisitor interface { Visit(n Node) }
        )
        type ID string
        func (t *Tree[T]) Insert(v interface{}) error { return nil }
        func main() { f := func() {} ; f() }
        """) == ["Tree", "Node", "Visitor", "ID", "Tree.Insert", "main"])
    }

    @Test func rust() {
        #expect(outline(.rust, """
        pub struct Point<'a> { x: &'a str }
        pub(crate) enum Kind { A, B }
        trait Draw { fn draw(&self); fn twice(&self) { self.draw(); } }
        impl<'a> Draw for Point<'a> { fn draw(&self) {} }
        mod tests { #[test] fn works() {} }
        macro_rules! square { ($x:expr) => { $x * $x }; }
        """) == [
            "Point", "Kind", "Draw", "  draw", "  twice", "Draw for Point<'a>", "  draw", "tests", "  works", "square",
        ])
    }

    @Test func kotlin() {
        #expect(outline(.kotlin, """
        data class User(val name: String = "") {
            fun greet() = "hi"
            companion object { fun of(): User = User() }
        }
        enum class Mode { ON }
        object Registry { fun <T> add(item: T) { println(item::class) } }
        fun String.shout(): String { return uppercase() }
        """) == ["User", "  greet", "  object", "    of", "Mode", "Registry", "  add", "String.shout"])
    }

    @Test func php() {
        #expect(outline(.php, """
        <?php
        interface HasName { public function name(): string; }
        final class User extends Model implements HasName {
            public function name(): string { return User::class; }
        }
        function helper(array $a = []) { $f = function () {}; }
        """) == ["HasName", "  name", "User", "  name", "helper"])
    }

    @Test func pythonAndRuby() {
        #expect(outline(.python, """
        class A(Base):
            '''
            def quoted(self):
            '''
            @property
            def x(self): return 1

            async def y(self):
                def inner(): pass
        def top(): pass
        """) == ["A", "  x", "  y", "    inner", "top"])
        #expect(outline(.ruby, """
        module Shop
          class Cart < Base
            def self.build; end
            def empty?
            end
          end
        end
        """) == ["Shop", "  Cart", "    self.build", "    empty?"])
    }

    // MARK: Languages without one

    @Test func c() {
        #expect(outline(.c, #"""
        #include <stdio.h>
        #define LOOP(x) for (;;) { \
            x(); }
        MODULE_LICENSE("GPL");
        typedef struct { int x; } Point;
        typedef struct Node { struct Node *next; } Node;
        typedef void (*callback)(int);
        enum mode { ON, OFF };
        struct point origin = { 0 };
        static int table[] = { 1, 2 };
        extern "C" { int shared(void); }
        #pragma mark - Drawing
        /* int commented(void) { */
        static struct point *make_point(int x, int y) {
            if (x) { return call(y); }
            for (int i = 0; i < 3; i++) { }
            return 0;
        }
        int main(int argc, char **argv)
        {
            printf("{");
        }
        """#) == ["Point", "Node", "mode", "shared", "Drawing", "make_point", "main"])
    }

    @Test func cpp() {
        #expect(outline(.cpp, """
        namespace app::ui {
        template <class T, typename U = std::vector<T>>
        class API_EXPORT Widget final : public Base<T> {
        public:
            explicit Widget(int size) : size_(size), data_{size} { init(); }
            ~Widget() override;
            Q_INVOKABLE void draw(const std::function<void(int)>& f = {}) const noexcept;
            bool operator==(const Widget& other) const { return true; }
            std::vector<int> items() const { return {}; }
        private:
            int size_ = 0;
            std::function<void(int)> callback_;
            enum class State { On };
        };
        }
        void app::ui::Widget::draw() const { if (x) {} }
        TEST(Widget, Draws) { EXPECT_EQ(1, 1); }
        auto lambda = [](int x) { return x; };
        """) == [
            "app::ui", "  Widget", "    Widget", "    ~Widget", "    draw", "    operator==", "    items", "    State",
            "app::ui::Widget::draw", "TEST(Widget, Draws)",
        ])
    }

    @Test func objectiveC() {
        #expect(outline(.objectiveC, """
        #import "Box.h"
        @class Other;
        @protocol Later;
        @interface Box : NSObject <NSCopying> {
            int _x;
        }
        @property (nonatomic, copy) void (^done)(BOOL);
        - (void)setWidth:(int)width height:(int)height;
        + (instancetype)box;
        @end
        @implementation Box (Drawing)
        static void helper(int x) { }
        #pragma mark - Size
        - (void)setWidth:(int)width height:(int)height
        {
            [self draw:^(int x) { }];
        }
        @end
        int main(void) { return 0; }
        """) == [
            "Box", "  setWidth:height:", "  box", "Box (Drawing)", "  helper", "  Size", "  setWidth:height:", "main",
        ])
    }

    @Test func java() {
        #expect(outline(.java, """
        package a.b;
        @Service(name = "x", types = {A.class})
        public class Cart<T extends Item> implements Shop {
            private final List<T> items = new ArrayList<>();
            private Runnable r = new Runnable() { public void run() {} };
            static { load(); }
            @Inject public Cart(@Named("a") int size) { super(size); }
            @Override
            public <K> Map<K, T> group(Function<T, K> f) throws IOException { return null; }
            abstract void later();
            enum Mode { ON(1) { }, OFF(2); Mode(int x) {} int value() { return 1; } }
            interface Listener { void changed(int x); }
            record Pair(int a, int b) { }
        }
        """) == [
            "Cart", "  Cart", "  group", "  later", "  Mode", "    Mode", "    value", "  Listener", "    changed", "  Pair",
        ])
    }

    @Test func csharp() {
        #expect(outline(.csharp, """
        using System;
        namespace Shop.Core
        {
            [Serializable, Obsolete("x")]
            public class Cart<T> : Base where T : new()
            {
                public int Count { get; set; }
                public int Twice => Compute(2);
                public Cart(int size) : base(size) { }
                public new async Task<T> Load(string url) { await Get(url); }
                public int Add(int x) => x + 1;
                public static bool operator ==(Cart<T> a, Cart<T> b) { return true; }
            }
            public record Point(int X, int Y);
            interface IShape { double Area(); }
        }
        """) == ["Shop.Core", "  Cart", "    Cart", "    Load", "    Add", "    operator ==", "  Point", "  IShape", "    Area"])
    }

    @Test func dart() {
        #expect(outline(.dart, """
        import 'x.dart';
        class Home extends StatelessWidget with Mix {
          const Home({super.key, this.title = ''});
          Home.named(this.title);
          final String title;
          @override
          Widget build(BuildContext context) { return Text(title); }
          int twice(int x) => x * 2;
        }
        extension Shout on String { String shout() => toUpperCase(); }
        void main() { runApp(Home()); }
        """) == ["Home", "  Home", "  Home.named", "  build", "  twice", "Shout", "  shout", "main"])
    }

    @Test func css() {
        #expect(outline(.css, """
        /* .no { } */
        @import url("a.css");
        .card, .tile > a[href="{x}"] { color: red; }
        @media (max-width: 600px) {
          .card:not(.big) { display: none }
        }
        """) == [".card, .tile > a[href=\" x \"]", "@media (max-width: 600px)", "  .card:not(.big)"])
    }

    // MARK: Data and scripts

    @Test func json() {
        #expect(outline(.json, #"""
        { "name": "x", "scripts": { "build": "tsc", "nested": { "a": 1 } }, "files": [ { "path": "a", "tags": [] } ] }
        """#) == ["name", "scripts", "  nested", "files", "  tags"])
    }

    @Test func yaml() {
        #expect(outline(.yaml, """
        name: CI
        on:
          push:
            branches: [main]
        # jobs2:
        jobs:
          build: # here
            runs-on: macos
            steps:
              - name: Test
                run: |
                  echo:
                  nothing:
                with:
                  a: 1
          "quoted key":
            x: 1
        """) == ["name", "on", "  push", "jobs", "  build", "    steps", "      with", "  quoted key"])
    }

    @Test func otherFiles() {
        #expect(outline(.toml, "a = 1\n[package]\n[package.meta] # x\n[[bin]]\nlist = [\n  [1],\n]") == ["package", "  package.meta", "bin"])
        #expect(outline(.shell, "build() {\n  x\n}\nfunction clean {\n}\n# no() {\n") == ["build", "clean"])
        #expect(outline(.makefile, ".PHONY: all\nX := 1\nall: build\n\techo a:b\nbuild/%.o: src\n") == ["all", "build/%.o"])
        #expect(outline(.dockerfile, "FROM node:20 AS build\nRUN x\nFROM alpine\n") == ["build", "alpine"])
        #expect(outline(.sql, "CREATE TABLE IF NOT EXISTS users (id int);\n-- create table no\ncreate or replace function f() returns int") == ["users", "f"])
        #expect(outline(.html, "<h1 class='a'>One &amp; <b>only</b></h1>\n<!-- <h2>no</h2> -->\n<header></header>\n<h2>Two</h2>") == ["One & only", "  Two"])
        #expect(outline(.diff, "diff --git a/x y.txt b/x y.txt\n--- a/x y.txt\n+++ b/x y.txt\n@@ -1 +1 @@\n-a\n+b\n") == ["x y.txt"])
        #expect(outline(.diff, "--- old.c\t2020\n+++ new.c\t2021\n") == ["new.c"])
    }

    @Test(arguments: SyntaxLanguage.allCases)
    func unfinishedTextIsReadToTheEnd(_ language: SyntaxLanguage) {
        for text in ["", "}", "{", ")}]{(", "class", "class A {", "\"", "/*", "a(b) {{{ ;;; }", "\r\n{\r}\n", "#", "- (", "@end }", "{\"a\":"] {
            _ = outline(language, text)
        }
    }
}
