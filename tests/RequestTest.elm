module RequestTest exposing (suite)

{-| Request.encode produces exactly the shared fixtures of requests, which the bridge is sent
(tests/fixtures/requests.json, tests/bridge.test.mjs). -}

import Edit
import Expect
import Fixtures
import Json.Decode as D
import Json.Encode as E
import Query
import Request exposing (Request(..), TabRequest(..))
import Route
import Same
import Search exposing (Filter(..))
import Test exposing (Test, describe, test)


expected : List ( String, Request )
expected =
    [ ( "sign in", SignIn )
    , ( "list the forks", Forks )
    , ( "list a repository's branches and tags", Refs { owner = "bob", repo = "Taxonomy" } )
    , ( "list the open pull requests", Pulls )
    , ( "open the bundled file", bundled (Open (Request.From Route.Bundled)) )
    , ( "open a file from disk", About "local-1" (Open (Request.Text "$TAXONOMY")) )
    , ( "open a branch", About "gh:bob/Taxonomy@units" (Open (Request.From (branch "units"))) )
    , ( "open a pull request", About "gh:bob/Taxonomy#8" (Open (Request.From (Route.Pull { owner = "bob", repo = "Taxonomy", number = 8 }))) )
    , ( "a page of the list", bundled (Query (Query.ListPage { search = search [ Text "power" ], after = "ACInput", limit = 100 })) )
    , ( "count a search with every filter", bundled (Query (Query.ListCount (search everyFilter))) )
    , ( "the members of an object", bundled (Query (Query.Members "Device")) )
    , ( "schemas to refer to", bundled (Query (Query.Suggestions { parentKind = "object", relation = Edit.Properties, schema = "Device", text = "prod", after = ( -1, "" ), limit = 50 })) )
    , ( "names for the search box", bundled (Query (Query.Names { text = "prod", limit = 8 })) )
    , ( "the overview", bundled (Query Query.Overview) )
    , ( "a schema's header", bundled (Query (Query.Header "ProdType")) )
    , ( "a schema's references", bundled (Query (Query.References "ProdType")) )
    , ( "a schema's primitives", bundled (Query (Query.Primitives "ProdType")) )
    , ( "a schema's enumeration constants", bundled (Query (Query.EnumConsts "ProdType")) )
    , ( "a schema's users", bundled (Query (Query.Users "ProdType")) )
    , ( "make an edit", bundled (Apply (Edit.SetDescription "ACInput" "Edited.")) )
    , ( "undo", bundled Undo )
    , ( "redo", bundled Redo )
    , ( "list the changes", bundled Changes )
    , ( "take a change back", bundled (Revert { indexes = [ 0 ], listed = [ Edit.encode (Edit.SetDescription "ACInput" "Edited.") ] }) )
    , ( "edit again", bundled (Apply (Edit.SetDescription "ACInput" "Edited again.")) )
    , ( "compare with an open file from disk", bundled (Compare (Route.Local 1)) )
    , ( "compare with a branch that is not open", About "local-1" (Compare (branch "other")) )
    , ( "bring in what is compared", About "local-1" (BringIn { from = Route.Bundled, dropped = [], listed = [ Edit.encode (Edit.SetDescription "ACInput" "Edited again.") ] }) )
    , ( "an example", bundled (Example { schema = "Device", seed = 7, depth = 2, open = [ [ "ProdMfr" ] ] }) )
    , ( "copy the whole example", bundled (DeliverExample Request.ToClipboard { schema = "ACInput", seed = 7 }) )
    , ( "a definition", bundled (Definition "ACInput") )
    , ( "download a definition", bundled (DeliverDefinition Request.Download "ACInput") )
    , ( "export the compact form", bundled (Export Request.Compact) )
    , ( "export the core form", bundled (Export Request.Core) )
    , ( "copy a text", Copy "- One change" )
    , ( "save on a new branch", bundled (Save (Request.New "mine") { message = "Describe ACInput" }) )
    , ( "rename a tab's database", bundled (Rename "gh:bob/Taxonomy@mine") )
    , ( "save onto its branch", About "gh:bob/Taxonomy@mine" (Save Request.ItsOwn { message = "Again" }) )
    , ( "open a pull request from it", About "gh:bob/Taxonomy@mine" (OpenPull "Describe ACInput") )
    , ( "a pull request as it is now", Pull eight )
    , ( "approve", About "gh:bob/Taxonomy#8" (Review eight { review = Request.Approve, body = "" }) )
    , ( "request changes", About "gh:bob/Taxonomy#8" (Review eight { review = Request.RequestChanges, body = "Say why." }) )
    , ( "merge", About "gh:bob/Taxonomy#8" (Merge eight) )
    , ( "close a tab", About "local-1" Close )
    , ( "sign out", SignOut )
    ]


bundled : TabRequest -> Request
bundled =
    About "bundled"


search : List Filter -> Query.Search
search filters =
    { filters = filters, problems = [ "ACInput" ], changed = [ "Device" ] }


everyFilter : List Filter
everyFilter =
    [ Text "a", Kind "itemtype", In "Device", InDeep "Device", Contains "ProdMfr", ContainsDeep "ProdMfr", Root, Unused, Undescribed, Deprecated, Problems, Changed ]


branch : String -> Route.Source
branch ref =
    Route.GitHub { owner = "bob", repo = "Taxonomy", ref = ref }


eight : Request.PullNumber
eight =
    { repo = "bob/Taxonomy", number = 8 }


suite : Test
suite =
    describe "Request.encode produces the shared fixtures"
        [ Same.fixtures "request" Fixtures.requests (List.map (Tuple.mapSecond (Request.encode 0 >> withoutId)) expected)
        , test "a request carries its id" (\_ -> Expect.equal (Ok 7) (D.decodeValue (D.field "id" D.int) (Request.encode 7 SignOut)))
        ]


withoutId : E.Value -> E.Value
withoutId value =
    D.decodeValue (D.keyValuePairs D.value) value
        |> Result.withDefault []
        |> List.filter (Tuple.first >> (/=) "id")
        |> E.object
