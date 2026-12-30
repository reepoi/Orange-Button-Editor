module Same exposing (fixtures)

{-| Whether an encoder produces the shared fixtures: the same ones, in the same order, each the
same JSON. -}

import Expect
import Json.Decode as D
import Json.Encode as E
import Test exposing (Test, describe, test)


{-| field holds the encoded value in each fixture, beside its name -}
fixtures : String -> String -> List ( String, E.Value ) -> Test
fixtures field json produced =
    case D.decodeString (D.list (D.map2 Tuple.pair (D.field "name" D.string) (D.field field D.value))) json of
        Err e ->
            test "the fixtures parse" (\_ -> Expect.fail (D.errorToString e))

        Ok expected ->
            describe "each fixture"
                (test "the same fixtures, in the same order"
                    (\_ -> Expect.equal (List.map Tuple.first expected) (List.map Tuple.first produced))
                    :: List.map2
                        (\( name, value ) ( _, made ) -> test name (\_ -> Expect.equal (normalize value) (normalize made)))
                        expected
                        produced
                )


{-| JSON with object keys sorted, so key order does not matter -}
normalize : D.Value -> String
normalize value =
    E.encode 0 (canonical value)


canonical : D.Value -> E.Value
canonical value =
    case D.decodeValue (D.keyValuePairs D.value) value of
        Ok pairs ->
            if isObject value then
                E.object (pairs |> List.sortBy Tuple.first |> List.map (Tuple.mapSecond canonical))

            else
                value

        Err _ ->
            case D.decodeValue (D.list D.value) value of
                Ok items ->
                    E.list canonical items

                Err _ ->
                    value


isObject : D.Value -> Bool
isObject value =
    case D.decodeValue (D.list D.value) value of
        Ok _ ->
            False

        Err _ ->
            case D.decodeValue (D.keyValuePairs D.value) value of
                Ok _ ->
                    True

                Err _ ->
                    False
