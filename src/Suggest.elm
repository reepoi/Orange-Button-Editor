module Suggest exposing
    ( blankOffer
    , moreSuggestions
    , searchUpdated
    , suggest
    , suggestionsArrived
    , suggestionsDecoder
    , visibleCompletions
    )

{-| Suggestions for a reference being picked and for the search box.
-}

import Answer
import Dialogs exposing (newRelation, setNew)
import Edit exposing (Relation(..))
import Json.Decode as D
import Json.Encode as E
import Model exposing (..)
import Requests exposing (andThen, forget, isSearchSuggest, query, setParams)
import Search
import Taxonomy as T exposing (kindLabel)


suggest : SuggestFor -> String -> String -> Relation -> String -> String -> Model -> ( Model, Cmd Msg )
suggest for db parentKind relation self text model =
    -- a new text: answers for the old one are no use
    forget db (\p -> p == PSuggest for || p == PSuggestMore for) model
        |> suggestPage (PSuggest for) db parentKind relation self text ( -1, "" )


{-| A page of suggestions: the first (PSuggest: a new text, whose answer replaces the list), or
the one after a cursor (PSuggestMore: appended as the list scrolls) -}
suggestPage : TabPurpose -> String -> String -> Relation -> String -> String -> SuggestCursor -> Model -> ( Model, Cmd Msg )
suggestPage purpose db parentKind relation self text ( later, name ) =
    query purpose
        db
        T.suggestSql
        [ Search.likePrefix text
        , E.string parentKind
        , E.string (Edit.relationToString relation)
        , Search.like text
        , E.string self
        , Search.likePrefix text
        , E.int later
        , E.string name
        ]


type alias Suggestion =
    { name : String, kind : String, later : Int }


{-| The search box's come as one page, so its rows say nothing of where a next one starts -}
suggestionsDecoder : SuggestFor -> D.Decoder (List Suggestion)
suggestionsDecoder for =
    Answer.rows
        (D.map3 Suggestion
            (D.field "name" D.string)
            (D.field "kind" D.string)
            (case for of
                ForSearch _ ->
                    D.succeed 0

                _ ->
                    D.field "later" D.int
            )
        )


{-| A page of suggestions arrived: it replaces the list, or extends it as it scrolls. A full
page means there may be more, starting after its last row. -}
suggestionsArrived : String -> SuggestFor -> Bool -> List Suggestion -> Model -> Model
suggestionsArrived db for append rows model =
    let
        found =
            List.map (\r -> ( r.name, r.kind )) rows

        next =
            if List.length rows < T.suggestPageSize then
                Nothing

            else
                List.reverse rows |> List.head |> Maybe.map (\r -> ( r.later, r.name ))

        extend old new =
            if append then
                old ++ new

            else
                new
    in
    case for of
        ForSearch prefix ->
            setList db (\l -> { l | completions = List.map (\r -> ( prefix ++ r.name, kindLabel r.kind )) rows, completionIndex = 0 }) model

        ForPicker ->
            setSchema db (\s -> { s | picker = Maybe.map (\p -> { p | suggestions = extend p.suggestions found, next = next }) s.picker }) model

        ForNew ->
            setNew
                (\d ->
                    if d.db == db then
                        { d | suggestions = extend d.suggestions (List.filter (\( n, _ ) -> not (List.member n d.children)) found), next = next }

                    else
                        d
                )
                model


{-| The next page when a list of suggestions is scrolled near its end -}
moreSuggestions : SuggestFor -> Scroll -> Model -> ( Model, Cmd Msg )
moreSuggestions for s model =
    if s.top + s.client < s.height - 100 then
        ( model, Cmd.none )

    else
        case ( for, model.dialog ) of
            ( ForPicker, _ ) ->
                onHeader
                    (\db page header m ->
                        case page.picker |> Maybe.andThen (\p -> p.next |> Maybe.map (Tuple.pair p)) of
                            Just ( picker, after ) ->
                                setSchema db (\x -> { x | picker = Just { picker | next = Nothing } }) m
                                    |> suggestPage (PSuggestMore for) db header.kind picker.relation header.name picker.text after

                            Nothing ->
                                ( m, Cmd.none )
                    )
                    model

            ( ForNew, Just (NewDialog d) ) ->
                case ( d.next, newRelation d ) of
                    ( Just after, Just relation ) ->
                        setNew (\x -> { x | next = Nothing }) model
                            |> suggestPage (PSuggestMore for) d.db d.kind relation "" d.query after

                    _ ->
                        ( model, Cmd.none )

            _ ->
                ( model, Cmd.none )


{-| The search box changed: the URL takes the query, and the word being typed gets its
completions -}
searchUpdated : (Search.Box -> Search.Box) -> Model -> ( Model, Cmd Msg )
searchUpdated change =
    onCurrent
        (\db _ ws model ->
            let
                box =
                    change ws.list.searchBox

                complete completions =
                    setList db (\l -> { l | searchBox = box, trail = [], completionIndex = 0, completions = completions })
                        >> forget db isSearchSuggest
            in
            (case Search.completion (Search.currentWord box.input) of
                Search.Offer found ->
                    ( complete (Search.withoutPresent box.pills found) model, Cmd.none )

                Search.Names prefix text ->
                    -- the ones for the word before stay while they fit, until the answer
                    complete ws.list.completions model
                        |> query (PSuggest (ForSearch prefix)) db T.namesSql [ Search.like text, Search.likePrefix text ]

                _ ->
                    ( complete (blankOffer box) model, Cmd.none )
            )
                |> andThen (setParams False (\p -> { p | q = Search.toQuery box }))
        )


{-| An empty search box offers the filters, but those its pills already use -}
blankOffer : Search.Box -> List ( String, String )
blankOffer box =
    if String.trim box.input == "" then
        Search.offerable box.pills

    else
        []


{-| The completions that still fit the word being typed: an answer for an earlier word
shows only while it still fits, until the answer for this one arrives -}
visibleCompletions : ListPage -> List ( String, String )
visibleCompletions l =
    let
        word =
            String.toLower (Search.currentWord l.searchBox.input)
    in
    if String.trim l.searchBox.input == "" then
        -- the filters an empty box offers (blankOffer)
        l.completions

    else if word == "" then
        []

    else
        List.filter (\( chosen, _ ) -> String.contains word (String.toLower chosen)) l.completions
