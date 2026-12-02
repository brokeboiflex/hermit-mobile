import Foundation
import HappyWire
import XCTest
@testable import HappyCore

/// Home's projects (`HomeProjects`): every project, empty ones too, under
/// a heading that makes one; each folding its chats and worktrees, with a
/// compose of its own; and the routes that make projects and their chats.
final class HomeProjectsTests: XCTestCase {
    /// A project with chats (one working, one waiting on a question), an
    /// empty one, and one with a worktree holding a chat.
    static let fixture = #"""
    {"cursor":"c1","profile":{"userId":"me"},"userSettings":[],
     "projects":[
       {"id":"app","name":"App","orderKey":"a","status":"active","avatar":{"kind":"image","thumbhash":"t"},"agents":[
         {"id":"c1","workspaceId":"app","title":"Fix login","status":"working"},
         {"id":"c2","workspaceId":"app","title":"Release notes","status":"idle","pendingQuestionId":"q1"}]},
       {"id":"empty","name":"Empty","orderKey":"b","status":"active","agents":[]},
       {"id":"tree","name":"Tree","orderKey":"c","status":"active","agents":[]},
       {"id":"gone","name":"Gone","orderKey":"d","status":"archived","agents":[]}],
     "workspaces":[
       {"id":"wt","projectId":"tree","parentId":"tree","name":"fix-bug","kind":"worktree","status":"active","orderKey":"a","agents":[
         {"id":"c3","workspaceId":"wt","title":"Bug hunt","status":"idle"}]}],
     "bots":[{"id":"cos","name":"Chief of Staff","systemKey":"chief_of_staff","kind":"shared","status":"active","agent":{"id":"cos-a","workspaceId":"w","status":"idle"}}],
     "tasks":[],"taskMemberships":[]}
    """#

    private func sidebar() throws -> [Row] {
        let desktop = try JSONDecoder().decode(DesktopSnapshot.self, from: Data(Self.fixture.utf8))
        return Rows.visible(SidebarRows.make(desktop, settings: [:]))
    }

    func testEveryProjectIsListedUnderItsHeadingEmptyOnesToo() throws {
        let rows = HomeProjects.rows(try sidebar(), folded: [], heading: "Projects")
        let home = Drawer.home(rows)
        XCTAssertEqual(home.map(\.id), [
            "bot:cos", "direct:projects",
            "project:app", "session:c1", "session:c2",
            "project:empty",
            "project:tree", "workspace:wt", "session:c3",
        ])
        let heading = try XCTUnwrap(home.first { $0.id == "direct:projects" })
        XCTAssertEqual(heading.kind, .section)
        XCTAssertEqual(heading.label, "Projects")
        XCTAssertEqual(heading.trailingAction, .add)
        XCTAssertNil(heading.collapsed, "the heading itself folds nothing")
    }

    /// A project folds what nests under it; an empty one has nothing to
    /// fold. Each project and worktree has its compose; its chats don't.
    func testProjectsFoldAndComposeWhereTheyCan() throws {
        let rows = HomeProjects.rows(try sidebar(), folded: [], heading: "Projects")
        func row(_ id: String) throws -> Row { try XCTUnwrap(rows.first { $0.id == id }, id) }
        XCTAssertEqual(try row("project:app").collapsed, false)
        XCTAssertNil(try row("project:empty").collapsed)
        XCTAssertEqual(try row("project:tree").collapsed, false)
        for id in ["project:app", "project:empty", "project:tree", "workspace:wt"] {
            XCTAssertEqual(try row(id).trailingAction, .compose, id)
        }
        for id in ["session:c1", "session:c2", "session:c3", "bot:cos"] {
            XCTAssertNil(try row(id).trailingAction, id)
        }
        // The chats keep the status their rows draw.
        XCTAssertEqual(try row("session:c1").status, .working)
        XCTAssertEqual(try row("session:c2").status, .awaitingInput)
        XCTAssertEqual(try row("session:c3").depth, 2)
    }

    /// A project wears its own picture; one without is a folder, a
    /// worktree a branch.
    func testMarks() throws {
        let rows = HomeProjects.rows(try sidebar(), folded: [], heading: "Projects")
        XCTAssertEqual(rows.first { $0.id == "project:app" }?.mark, .image(path: "/v0/projects/app/avatar", thumbhash: "t"))
        XCTAssertEqual(rows.first { $0.id == "project:empty" }?.mark, .glyph(HomeProjects.folderGlyph))
        XCTAssertEqual(rows.first { $0.id == "workspace:wt" }?.mark, .glyph(HomeProjects.worktreeGlyph))
    }

    func testAFoldedProjectHidesWhatIsInIt() throws {
        let rows = HomeProjects.rows(try sidebar(), folded: ["tree", "app"], heading: "Projects")
        XCTAssertEqual(Drawer.home(rows).map(\.id), ["bot:cos", "direct:projects", "project:app", "project:empty", "project:tree"])
        XCTAssertEqual(rows.first { $0.id == "project:app" }?.collapsed, true)
        // Folding an empty project changes nothing.
        XCTAssertEqual(HomeProjects.rows(try sidebar(), folded: ["empty"], heading: "Projects").count, rows.count + 4)
    }

    func testFoldingTogglesOneProject() {
        XCTAssertEqual(HomeProjects.toggled([], "a"), ["a"])
        XCTAssertEqual(HomeProjects.toggled(["a", "b"], "a"), ["b"])
    }

    /// Where the computer makes no projects the divider stays, and nothing
    /// makes one.
    func testNoHeadingWhereNoProjectsAreMade() throws {
        let rows = HomeProjects.rows(try sidebar(), folded: [], heading: nil)
        let divider = try XCTUnwrap(rows.first { $0.id == "direct:projects" })
        XCTAssertEqual(divider.kind, .separator)
        XCTAssertNil(divider.trailingAction)
    }

    func testAComposeStartsInItsProjectOrWorktree() throws {
        let rows = HomeProjects.rows(try sidebar(), folded: [], heading: "Projects")
        XCTAssertEqual(HomeProjects.workspace(try XCTUnwrap(rows.first { $0.id == "project:empty" })), NewTask.Workspace(id: "empty", name: "Empty"))
        XCTAssertEqual(HomeProjects.workspace(try XCTUnwrap(rows.first { $0.id == "workspace:wt" })), NewTask.Workspace(id: "wt", name: "fix-bug", isWorktree: true))
        XCTAssertNil(HomeProjects.workspace(try XCTUnwrap(rows.first { $0.id == "session:c1" })))
        XCTAssertEqual(HomeProjects.projectId(try XCTUnwrap(rows.first { $0.id == "project:tree" })), "tree")
    }

    // MARK: The routes

    func testFoldersAreListedAndHomeIsReadEitherWay() async throws {
        let listing = #"{"folder":{"path":"/Users/me","name":"me","parent":"/Users","home":true},"entries":[{"name":"app","path":"/Users/me/app","projectId":"app","git":true},{"name":"notes","path":"/Users/me/notes","projectId":null,"git":false}]}"#
        let transport = Recorder(answers: ["GET /v0/folders": (200, listing), "GET /v0/folders?path=%2Fsrv%2Fcode": (200, #"{"folder":{"path":"/srv/code","name":"code","parent":"/srv","home":"/Users/me"},"entries":[],"truncated":true}"#)])
        let client = AgentClient(transport: transport, token: "t")
        let home = try await client.folders(in: nil)
        XCTAssertEqual(home.folder, FolderListing.Folder(path: "/Users/me", name: "me", parent: "/Users", isHome: true))
        XCTAssertEqual(home.entries, [.init(name: "app", path: "/Users/me/app", projectId: "app", git: true), .init(name: "notes", path: "/Users/me/notes")])
        XCTAssertFalse(home.truncated)
        let code = try await client.folders(in: "/srv/code")
        XCTAssertFalse(code.folder.isHome, "home named by its path, another folder's")
        XCTAssertTrue(code.truncated)
    }

    func testProjectsAreAddedMadeAndCloned() async throws {
        let project = #"{"project":{"id":"p1","name":"site","compute":{"type":"host","path":"/Users/me/site"},"initialization":{"status":"ready"}}}"#
        let cloning = #"{"project":{"id":"p2","name":"rig","compute":{"type":"host","path":null},"initialization":{"status":"initializing"}}}"#
        let transport = Recorder(answers: ["POST /v0/projects": (200, project), "POST /v0/projects/clone": (202, cloning),
                                           "POST /v0/agents": (201, #"{"agent":{"id":"a1"}}"#)])
        let client = AgentClient(transport: transport, token: "t")
        let added = try await client.addProject(path: "/Users/me/site")
        XCTAssertEqual(added, AddedProject(id: "p1", name: "site", path: "/Users/me/site"))
        _ = try await client.addProject(path: "/Users/me/new", create: true)
        let cloned = try await client.cloneProject(repository: "slopus/rig", name: "rig")
        XCTAssertEqual(cloned, AddedProject(id: "p2", name: "rig", initializing: true))
        let agent = try await client.createAgent(id: "a1", workspaceId: "p1", mutationId: "m1")
        XCTAssertEqual(agent, "a1")
        let bodies = transport.requests.map(\.body)
        XCTAssertEqual(bodies, [
            .object(["path": .string("/Users/me/site")]),
            .object(["path": .string("/Users/me/new"), "create": .bool(true)]),
            .object(["name": .string("rig"), "source": .object(["kind": .string("github"), "repository": .string("slopus/rig")])]),
            .object(["id": .string("a1"), "workspaceId": .string("p1"), "mutationId": .string("m1")]),
        ])
    }

    /// A refusal carries the computer's own words.
    func testARefusalSaysTheComputersWords() async {
        let transport = Recorder(answers: ["POST /v0/projects": (400, #"{"error":"The folder /Users/me/missing does not exist.","code":"invalid_request"}"#)])
        let client = AgentClient(transport: transport, token: "t")
        do {
            _ = try await client.addProject(path: "/Users/me/missing/new", create: true)
            XCTFail("refused")
        } catch {
            XCTAssertEqual(Store.describe(error), "The folder /Users/me/missing does not exist.")
        }
    }

    /// A new chat in a project is made there, under the ID named for it,
    /// and only once.
    func testANewChatInAProjectIsMadeThere() async throws {
        let transport = Recorder(answers: ["POST /v0/agents": (201, #"{"agent":{"id":"named"}}"#)])
        let task = NewTask(client: AgentClient(transport: transport, token: "t"), workspace: .init(id: "p1", name: "App"))
        let made = try await task.make()
        XCTAssertEqual(made, "named")
        _ = try await task.make()
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests.first?.body["id"], .string(task.agentId))
        XCTAssertEqual(transport.requests.first?.body["workspaceId"], .string("p1"))
    }

    func testRepositoriesAreReadAsTyped() {
        for typed in ["slopus/rig", " slopus/rig ", "https://github.com/slopus/rig", "github.com/slopus/rig.git", "https://www.github.com/slopus/rig/"] {
            XCTAssertEqual(GitHubRepository(typed)?.path, "slopus/rig", typed)
        }
        XCTAssertEqual(GitHubRepository("slopus/rig")?.name, "rig")
        for typed in ["", "rig", "slopus/rig/extra", "../rig", "slopus/..", "slo pus/rig", "https://gitlab.com/a/b/c"] {
            XCTAssertNil(GitHubRepository(typed), typed)
        }
    }

    func testFolderNames() {
        XCTAssertEqual(FolderName.valid("  New app "), "New app")
        for typed in ["", "  ", ".", "..", "a/b", "a\\b"] { XCTAssertNil(FolderName.valid(typed), typed) }
        XCTAssertEqual(FolderName.path("site", in: "/Users/me"), "/Users/me/site")
        XCTAssertEqual(FolderName.path("site", in: "/"), "/site")
        XCTAssertEqual(FolderName.path("site", in: "C:\\Users\\me"), "C:\\Users\\me\\site")
    }

    func testFoldsAreKeptOnThePhone() {
        let settings = LocalSettings(storage: InMemoryKeyValueStore())
        XCTAssertEqual(settings.foldedProjects, [])
        settings.foldedProjects = ["b", "a"]
        XCTAssertEqual(settings.foldedProjects, ["a", "b"])
        settings.clear()
        XCTAssertEqual(settings.foldedProjects, [])
    }
}

/// Answers `METHOD path` with its status and body, and keeps each request's body.
private final class Recorder: AgentTransport, @unchecked Sendable {
    struct Request { var method: String; var path: String; var body: JSONValue }
    let answers: [String: (Int, String)]
    private let lock = NSLock()
    private var asked: [Request] = []
    var requests: [Request] { lock.withLock { asked } }

    init(answers: [String: (Int, String)]) { self.answers = answers }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        let json = body.flatMap { try? JSONValue.decode($0) } ?? .null
        lock.withLock { asked.append(Request(method: method, path: path, body: json)) }
        guard let (status, answer) = answers["\(method) \(path)"] else { return HTTP1Response(status: 404) }
        return HTTP1Response(status: status, body: Data(answer.utf8))
    }
    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream { throw AgentClientError.invalidResponse }
    func reset() async {}
    func close() async {}
}
