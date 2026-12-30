module Answer exposing
    ( Opened
    , Saved
    , State
    , changes
    , definition
    , example
    , forks
    , opened
    , ownChanges
    , pulls
    , read
    , refs
    , rows
    , saved
    , state
    , user
    )

{-| Reading the bridge's answers, as Request writes what it is asked. An answer that is not in
the form expected is an error to show, never an empty result.
-}

import Dict exposing (Dict)
import Json.Decode as D exposing (Decoder)
import Model exposing (Changes, DefinitionLine, Fork, LineLink(..), PullInfo, PullSummary, pullInfoDecoder)
import Taxonomy as T


{-| What an answer holds, or why it cannot be read -}
read : Decoder a -> D.Value -> Result String a
read decoder value =
    D.decodeValue decoder value
        |> Result.mapError (\e -> "The editor could not read the answer (" ++ explain [] e ++ ").")


{-| Where the answer is wrong and how. D.errorToString also prints the answer, which can be
megabytes. -}
explain : List String -> D.Error -> String
explain path error =
    case error of
        D.Field name e ->
            explain (name :: path) e

        D.Index i e ->
            explain (String.fromInt i :: path) e

        D.OneOf errors ->
            -- the form that fits furthest in is the one meant: not null, for a value that is there
            case List.sortBy (depth >> negate) errors |> List.head of
                Just e ->
                    if depth e > 0 then
                        explain path e

                    else
                        at path "it has none of the forms expected"

                Nothing ->
                    at path "it has none of the forms expected"

        D.Failure why _ ->
            at path why


{-| How far into the answer an error is -}
depth : D.Error -> Int
depth error =
    case error of
        D.Field _ e ->
            1 + depth e

        D.Index _ e ->
            1 + depth e

        D.OneOf errors ->
            List.map depth errors |> List.maximum |> Maybe.withDefault 0

        D.Failure _ _ ->
            0


at : List String -> String -> String
at path why =
    if List.isEmpty path then
        why

    else
        String.join "." (List.reverse path) ++ ": " ++ why


user : Decoder { login : String, name : String }
user =
    D.map2 (\l n -> { login = l, name = n }) (D.field "login" D.string) (D.field "name" D.string)


forks : Decoder (List Fork)
forks =
    D.field "forks"
        (D.list (D.map3 Fork (D.field "owner" D.string) (D.field "repo" D.string) (D.field "defaultBranch" D.string)))


refs : Decoder { branches : List String, tags : List String }
refs =
    D.map2 (\b t -> { branches = b, tags = t })
        (D.field "branches" (D.list D.string))
        (D.field "tags" (D.list D.string))


pulls : Decoder (List PullSummary)
pulls =
    D.field "pulls"
        (D.list
            (D.map5 PullSummary
                (D.field "number" D.int)
                (D.field "title" D.string)
                (D.field "author" D.string)
                (D.field "head" D.string)
                (D.field "draft" D.bool)
            )
        )


type alias Opened =
    { commit : Maybe String
    , path : Maybe String
    , branch : Maybe { repo : String, branch : String }
    , pull : Maybe PullInfo
    , baseUnreadable : Bool
    , problems : List T.Problem
    }


{-| A file opened. One that is not from GitHub has null for what is said of GitHub. -}
opened : Decoder Opened
opened =
    D.map6 Opened
        (D.field "commit" (D.nullable D.string))
        (D.field "path" (D.nullable D.string))
        (D.field "branch" (D.nullable (D.map2 (\r b -> { repo = r, branch = b }) (D.field "repo" D.string) (D.field "branch" D.string))))
        (D.field "pull" (D.nullable pullInfoDecoder))
        (D.field "baseUnreadable" D.bool)
        problems


type alias State =
    { problems : List T.Problem, history : { undo : Int, redo : Int } }


{-| What an answer that changed a workspace says of it now -}
state : Decoder State
state =
    D.map2 State
        problems
        (D.field "history" (D.map2 (\u r -> { undo = u, redo = r }) (D.field "undo" D.int) (D.field "redo" D.int)))


problems : Decoder (List T.Problem)
problems =
    D.field "problems" (D.list T.problemDecoder)


rows : Decoder a -> Decoder (List a)
rows row =
    D.field "rows" (D.list row)


example : Decoder { value : T.Json, collapsed : Dict (List String) String }
example =
    let
        path =
            D.list (D.oneOf [ D.string, D.map String.fromInt D.int ])
    in
    D.map2 (\v c -> { value = v, collapsed = Dict.fromList c })
        (D.field "value" T.jsonDecoder)
        (D.field "collapsed" (D.list (D.map2 Tuple.pair (D.field "path" path) (D.field "schema" D.string))))


definition : Decoder (List DefinitionLine)
definition =
    let
        link =
            D.oneOf
                [ D.map DrillIn (D.field "in" D.string)
                , D.map GoTo (D.field "ref" D.string)
                ]
    in
    D.field "lines"
        (D.list (D.map3 DefinitionLine (D.index 0 D.string) (D.index 1 D.string) (D.index 2 (D.nullable link))))


changes : Decoder Changes
changes =
    D.map4 Changes
        (D.field "edits" (D.list D.value))
        (D.field "needs" (D.list (D.list D.int)))
        (D.field "neededBy" (D.list (D.list D.int)))
        (D.field "log" (D.list D.string))


{-| A workspace's own changes, with the schemas they change and how many are not saved -}
ownChanges : Decoder { own : Changes, changed : List String, unsaved : Int }
ownChanges =
    D.map3 (\o c u -> { own = o, changed = c, unsaved = u })
        changes
        (D.field "changed" (D.list D.string))
        (D.field "unsaved" D.int)


type alias Saved =
    { repo : String, branch : String, sha : String, url : String, theirs : Int }


saved : Decoder Saved
saved =
    D.map5 Saved
        (D.field "repo" D.string)
        (D.field "branch" D.string)
        (D.field "sha" D.string)
        (D.field "url" D.string)
        (D.field "theirs" D.int)
