module RouteTest exposing (suite)

{-| GitHub workspace URLs read back as the source they name (design doc, Workspace UI,
Navigation), refs with slashes too. -}

import Expect
import Route exposing (Route(..), SchemaTab(..), Source(..))
import Test exposing (Test, describe, test)
import Url


route : String -> Route
route path =
    Url.fromString ("http://localhost" ++ path)
        |> Maybe.map Route.fromUrl
        |> Maybe.withDefault NotFound


params : Route.Params
params =
    { q = "", selected = Nothing, tab = Details, seed = 1, changes = False, compare = Nothing }


suite : Test
suite =
    describe "GitHub routes"
        [ test "a branch, with the query" <|
            \_ ->
                route "/gh/reepoi/Orange-Button-Taxonomy/tree/main?s=Device&tab=openapi"
                    |> Expect.equal
                        (InWorkspace (GitHub { owner = "reepoi", repo = "Orange-Button-Taxonomy", ref = "main" })
                            { params | selected = Just "Device", tab = OpenApi }
                        )
        , test "a ref with slashes is the rest of the path" <|
            \_ ->
                route "/gh/o/r/tree/feature/units/v2"
                    |> Expect.equal (InWorkspace (GitHub { owner = "o", repo = "r", ref = "feature/units/v2" }) params)
        , test "it writes back the same URL" <|
            \_ ->
                let
                    r =
                        InWorkspace (GitHub { owner = "o", repo = "r", ref = "feature/units" }) { params | q = "kind:element" }
                in
                route (Route.toString r) |> Expect.equal r
        , test "without a ref it names nothing" <|
            \_ -> route "/gh/o/r/tree" |> Expect.equal NotFound
        , test "workspaces of different refs are different databases" <|
            \_ ->
                Route.dbName (GitHub { owner = "o", repo = "r", ref = "a" })
                    |> Expect.notEqual (Route.dbName (GitHub { owner = "o", repo = "r", ref = "b" }))
        , test "a pull request, by its number" <|
            \_ ->
                route "/gh/o/r/pull/12?view=changes"
                    |> Expect.equal (InWorkspace (Pull { owner = "o", repo = "r", number = 12 }) { params | changes = True })
        , test "a pull request's URL is written back the same" <|
            \_ ->
                let
                    r =
                        InWorkspace (Pull { owner = "o", repo = "r", number = 3 }) { params | selected = Just "Device" }
                in
                route (Route.toString r) |> Expect.equal r
        , test "a pull request with no number names nothing" <|
            \_ -> route "/gh/o/r/pull/x" |> Expect.equal NotFound
        , test "a pull request and a branch named like it are different databases" <|
            \_ ->
                Route.dbName (Pull { owner = "o", repo = "r", number = 1 })
                    |> Expect.notEqual (Route.dbName (GitHub { owner = "o", repo = "r", ref = "1" }))
        , test "what a workspace is compared with is in its URL" <|
            \_ ->
                route "/bundled?view=changes&compare=%2Fgh%2Fo%2Fr%2Ftree%2Ffeature%2Funits"
                    |> Expect.equal (InWorkspace Bundled { params | changes = True, compare = Just (GitHub { owner = "o", repo = "r", ref = "feature/units" }) })
        , test "a comparison is written back the same, whatever it is with" <|
            \_ ->
                [ Bundled, Local 2, Pull { owner = "o", repo = "r", number = 4 }, GitHub { owner = "o", repo = "r", ref = "main" } ]
                    |> List.map (\c -> InWorkspace (Local 1) { params | changes = True, compare = Just c })
                    |> List.map (\r -> route (Route.toString r) == r)
                    |> Expect.equal [ True, True, True, True ]
        , test "a comparison with nothing it can read is dropped" <|
            \_ -> route "/bundled?view=changes&compare=%2Fnowhere" |> Expect.equal (InWorkspace Bundled { params | changes = True })
        ]
