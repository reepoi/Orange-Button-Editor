module TaxonomyTest exposing (suite)

import Expect
import Fixtures
import Taxonomy
import Test exposing (Test, describe, test)


suite : Test
suite =
    describe "Taxonomy"
        [ test "the primitives are the core's, in its order" <|
            \_ -> Expect.equal Fixtures.primitiveProps Taxonomy.primitiveProps
        ]
