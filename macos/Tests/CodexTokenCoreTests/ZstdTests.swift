import Foundation
import Testing
@testable import CodexTokenCore

/// Zstandard frames written by the real libzstd (zstd CLI 1.6.0, level 3, checksum on, as DSH's node:zlib
/// zstdCompress writes them), built by a script from the DeepSeek checks' own events (DeepSeekChecks.cs) and a
/// DSH-shaped 157 KB log of made-up events (two blocks, Huffman literals, FSE sequence tables).
enum ZstdFixtures {
    static let frames: [String: String] = [
        "task1": "KLUv/QRYNQgA0g4sIFCHtg2GypBIs1Gb35r+/v9EDEQVegF6qn68wUdVJcIahPfwWCgUiUUirSV4iIzD0UPEQx7Py3IKUmgstRjrtoF8o9uajx"
            + "4iI+kGrIIociwFkOe1CxNo57Rjf9IdvXeFlUnQGVWIShJWWHbZ2U3Pt03KgDXn6Mwm1jyfllr+5BdpjvHRGdb+5BHbUOZtDL20WTEr4uFsM+G9"
            + "J6+taRvVR5gvWD56N202rOb6+XUO+k8hIKAiGTXyARXjkFvSEJwAwQvEZsScTpJixymqKFCdwQ7iwHMW3+8EIjDK6bWxvFDqQpKDqAy7ETBx5z"
            + "NLVWW78MAEIR64+3VeF2VYCV2KxPY9ATfS0+8=",
        "task2": "KLUv/QRYXQcAck8sH3BHzQFtxBKR1d3bOmkz7aTogdRfsAmN9jCxVH36YAKE9wKQesFDTBw2DxGPI43WRLkFUlCopJaeN4K0ct5WbR5iAp0LfI"
            + "Ec5KCSDSIirerJGljH1i0v6Wze82qsANAoJL+yHzmN29etps6W0+0oNVZjNmYcLcVppFLiJX2kuaU2ZqzmJY244qheMaw6q0n1HNhXCe8t6bMH"
            + "2SAiHukraW0wbXC18bazalDNrdNnB+slFQDACZz1Wd0W2C2vvlU31A1NC+q1Y1lZpS5FEgRBjY2Td8UMzbYRDlSKEOBuOngLwAsAKawpKEfoBy"
            + "k=",
        "running": "KLUv/QRYzQYAMg4pHmBn2wZG8ZBIq3Wb10Y02docKGSwZKzwwnKAQdjEMITWCBri4dfwfCSWMAVEQkmx7hrIJ7qr+deObsAmjJoioR/iIc9pDy"
            + "XQTGmmviT7tfYEK2LcEUUGGYYqHLus7J7n1x5koJbyO7JHJc+fhI4v+TWLKf4dUetLvliEMm9i6KTNiFkLZZsJrS15bT0/RESA/Caof5gvWP69"
            + "lzYb0mL9/CoH/SUTAINrZagGmmos28yS7QAxq9ClTIIgqLGReXd+mqVKs22EA5UiBLibDt6C+oJFChcKCjGBsBg=",
        "task3": "KLUv/QRYBQkAxhAzIUCJtg3WXL3SQ0TmXVXcP5gZfxWdN7CKHwYoV8gYNqxxASYAJwApAK20OTErgm1z4b0mr63oBxERyS+T+gfzB8s/76bNB9"
            + "VcP78sod8E523braaWrefbooSwGvv5smgxzyOVlDf5TZpb/PNltTd5gHUo8zKHuq355yEykO7APhJNVPpBRORZrbII2rF26026n/e+GjMgCAZl"
            + "l9kuegaF91CB1C4WDAGF4sG6NBZNSWo0VgBi8BAZiZ+HiAkkj2dFuUdicKikFuu2gjwTICDQQrkRO8BhEnLOJQV4vnAz5t2UcZShJGaeN6N8pa"
            + "9PGmFri6GCpdtOpfrQG2ihqVEvxrKSUpcgJEURn3zFjM22wYFKQoy7ad4CXgEprEEoBWImGQ==",
        "context": "KLUv/QRYVQMAQocXGpCpOd0/0Mve3qT7EA1JmtnMjJSBD2qM5YoTgEYDERFxkFYoTVDBZ0Mz6aSrQnxOBh3oHBU4/G396jS7ooRiy0varFEfIi"
            + "F9BK0P08qbz7v4JuoQbDtCOXP6i7FeAgIAYMhYe26eAV4xZbY=",
        "runningStart": "KLUv/QRYNQIApAN7InR5cGUiOiJ0dXJuL3N0YXJ0Iiwic2VxIjowLCJ0aW1lIjozMDAwMCwiZGF0YSI6e319CnN0ZXAxAwBAFmCRwoWCAsTKV4"
            + "4=",
        "rest": "KLUv/QRYNQcAsg8tH1Bp2wZGqL3SY9TmtxFR+L6WFKIKfTPbvLjyTGZqY3qF1trP9lIGekc+LdbHSXtIi3WhtYKGiDB+DRGNI4/nJLEFYlAklB"
            + "TrLoL8oruafw0RcXQFdoEo8kM0EvphQJ7TJmqgGdNMvUn2a+0LViVxVxQhKJFQhmSXmd3z/NqDENRiflf2qOX5k1DyJr/IYop/V9R6k2/y2np+"
            + "iAhw5HdB/cP8wfLvq1DmXQ6dtBkx6/PLJPSbEQAoa8AfMoaD9SwfiRYZsUqGuqBpQeU2lr0ptVJEpbGWedd/mqBKM2iEU1QRCgokxXBF",
        "big3": "KLUv/QRYrLQCOj5BKCZAS5oUG8i6OrBtK2oU5bc6WqRZYJ1jjJHITZt2JsW6ZSQMYwbIARYDQAJGAmTXk6rP1TN9c3Xk/aaMjkI238XGWqm619"
            + "m+jOKo4vlYMyUr9qx4VHJU5zKeVNV+N6PT5xZzp+i6K/kU0aU/HU8zH6u+dkcrMTpdncxW5ivRqp3TKA66uk26oet1I93InWkXIYlVpJbY0luu"
            + "EbnSq2qEyOy69566GbeIv2FV/pGiGd6lnLFTp+Z+Knla+lNyM2dv8ldSfjXC6/2ERiYsepHwRNOVrs6M0Mw6hWYcIgrJaoQmoXDIIqQfyeRIqO"
            + "B0cjq3sWOvd0RH50NC4obmymQ7YY96x6uSaap3V0uOvKBgVmYmskE4oF+rEQib00O+Es+dkFjZVI1rEhIHZVs0J3GF6jV1cVFqvtkUecjymM0c"
            + "vd6xqiulI2MLBwoGFBJIAHEWEw0NGCqVWqcxv+gi3yABtYjiJxZwGAqvrZtt/4wvYW7eFhQKWiSvuv6EBQTiyKH+ZMg98FFpxDf3ZJbukIwXFg"
            + "4MHLCAQCRqR2dGrLGlJRNzxGL73Iec8XBMODKc4uUluUEwHDjAHZ7HIcIBndggHBwYEhL1enm98mBAgECMKyUCkVhAIMjOazgkCqM4JBBHYVCA"
            + "BDUZxVEYXG4oRcMBDgQJBg4wwKFwIBoODgwEMAoFDg4MiYbCIIE/hnBwEMAhwcCBgcKghodCYTB3o2g4DgdADCCB4EACAaJYwEBQGCRIUCQ0HC"
            + "wkcAAD4AQccIDDoeHA4YBQGAYFwgAHHBAQBo7DAURhFAwHBIUEIBgOFAbFwgEBoUBhFAiHwgGKBYziYIABAaKhMCgWEAzFAgbdpx0McNDQcFAA"
            + "gcRxkGhQaGg4KDgklEMsBOKQsKBQc/KHBJqQtLBwYKDkXDI1CCwgEAiJhgYULCAQiUNC4rCgcEhIFBwUOGBIoGBh4cBAbZpgOEg0IHDgkGggqh"
            + "IACRIUDFg4cOCg4LCgkEBBggGGg0NDQYKBxMGBgsQCgoYDQ8HBgCBRkEhAQQENCAcHhoJEwyFRGEViAYdEsYBRHCQOEAoDX+iKRnFQQCFRGIhR"
            + "IODQUBgUCMcBgYMBQaIwisMBBiSKBQLWCp0IEZWRyfaNyZVlPonMYqtdMt7cmpvPbK4xKzH7NKqzxDcW6ax3Wrfb9pTNjOJg3cgaWy7LFpPymW"
            + "81NT/vjtxWJyebt2XT0hDHKI6hl1EcRKZL0pONyCaaEplDRsaeyy1PufQj4ZXJlqGbKUm+aWqXjY+GtLHXtbE9no57vp699qmvPU/XaNvRUlfq"
            + "n3QpsWz7aVZOs1PTDF2eDX3fRLelT+j+xLWVf7G4JOKOiFtWqZvKb3q9sxr1Rninm629zW13Yxt7hWbS/Hn7GaPalNhQaa7nvEpMyqQqe1mppj"
            + "VSZLz6vKZUz2f4sRKjK6M4aG7U25GNyFiaYs/ze8goDrKUHSn3VD3tbeKps6uZqxmWFdx1OtOaGeFMbb1RHFd6R3oziuNac6t1SGaoOuSZqdsZ"
            + "dthWndEQzeQQ3ek3M5O5x1OTMVm1U9O6S12GapmpjJg/kWFZlHF5NK6M3NXoel/FricjJ0dC9tl7Jldj1pfVdkGtV66bTJUQea6yM0SW/6nqvH"
            + "rFMlZF+ov8yj+ySL36lz+nTdVffjsnLxXVaBRH0dmN7kSV2xTnWlT5EPVMtWupZyn15lrJrd2akpOvSrnkzs2QuHUW925KXlo0Y0ZxUJFO/LQu"
            + "RrSIzZHjGTud1ImEpTFO7VqKtSbb2bR2YomELW2uN9Zqrd9ILEnLGv5Y1yiOYl/vfIqV1ucNrSzC2sxYWBMyjWVDVsjjSYWHBLnR3OVaKhyKpU"
            + "JKhSItuh1tWvf65zmRiPO6nfk/OwpUcy80FjMqXTzRJ9q1KqtZqqZt11xXP88aSXunmUOjTW1DsxHaTCOtV7xTidGWEpMRs4jZXY3d1WyOKNUr"
            + "urpv9JXJV47kymXlW1lM18q8ujJp1ZlV9Soo++WXzOvkVTOK4zY/1fjsbi+bakxG+VDNSUYqpVJNVaoKVd3lmvrobD7FT81McTye6lRRVaRa/m"
            + "mtt9watzq9H6tYt19knTRv6lJVqbKUZT5S94qFpMRS56mxSKQoRaT3V6k5nY3iqOMRRUrsuzO6TaSM7Ffm3NU7J6eamu7ymsi9aApry9mL1RqZ"
            + "Rzz7Tel8M43iILvYZK9RHDdxa6WSfWwnGsVBE97pbJpdkbVMNE27/WKfVtlVM/UpOqn/7mRGcZzGPn02Kc9N/RT/NPzPImZV88tt05/Ri+pFp4"
            + "lMtymROL6HRuifmns0i8pSY/5nTh+Jraaf2/AyM70R4W9mqIziuNKsL1uGr7J24dzG1ddUT31n2rpib2vP4vQK+mPLzIpjozj4OT8n1wnNbqQN"
            + "b2QkfswPh+eQNSFt8rl8fKmjvEZxnJmJnPKOnZxduZnyqTspstmjuVEcZWZ3xzmjMfE1GouRVJHduYhc1kXMyK1Zx+4/sdOjs5OdWicxzxwbnU"
            + "6noR/pRBrFMb/jnPUllh+XyOmvlFz/I7OTXTqVURwnsq8lKiOaORHfIfOZ6KaXacYoDuprqknd2GQ7mzouiphMTDdEraunJorJTGropCGyHjqp"
            + "1pB8iNKhy9yrJFX2WSSSWqQkRzqRxKoT4gMiLvkp7+kpY5Zprz1Z66NpWW8ZxUEtj+reW6Pj2ZLsL7LLKA6yVFROTSplZfOLdVLpS3qUsiolqt"
            + "StO1JepPzvUh9ZVptMRkee+jnSyEWXDW85cmh4pM9Inslf7jnskT8jf0a+jDxt5xvFUSOtNo8ZrcYoDiuWq8ydq5uKnCLv5Iiddd6w7qTRyZO1"
            + "o5MZEUkklcgk05k0OSbvaqo2w/MM5Za66HdorOQUKUOKDFklWSWlSk5PaidZkjeqC3nhry2FpDphUXrszAnLNEdnRGTCsgmpJftQlRnFYTuaSH"
            + "4T3kjIhLX50ZWQbiWkqpIqI7GjEt5riC4kV90+RVImu1Ec95t9qbGU8HfhjVEcdGH9up/fwunNSCh0k7AuSUizhRbWx6SZGguNvt6Y0VQ7L6M4"
            + "rMKbWIUzZ+sjU4XDMaqQUiFRSCYrGwpLISkUE2GVCMkojouQJMIq0pEvQroRoYiQqoyu3PsckR3ZdnS0Fu3orI6qzqbM5H71p2rKUmZSrxjrXL"
            + "/R0FA89jNLzU9+P7qiEyk1HdGVPkdW8/W+M/rI5miuNEacq957Y/bIKI7i1Y3iIB7xzGJXPSneaeSJldMZ3pxc6zcS3pyVydVL7nI/y8mV1d0o"
            + "jvbs3KpP5OqMznxWozjk5DxnNHd2I8fk7KrsLBqz14g1s7KysqJ6nZGLaK+bMrOMfrNNSbvUzfLzXaO7czuyojKKo4hMRxcZmeyGzITM5TIzsx"
            + "Iqen+QzTw93b4dtdiOfcdGdX1jIh+bMRdQx86qXjtfn92oZJikVZYiAIgIJBAA8xEIACAUEosJh2UStT4UAAEWEBJEQIx4aEwQiEtLYjUHQcYg"
            + "ZAwwhjFFAoTZMFirBpV/jhol5Mo9etiN7tsj/xxfs/dupWiPN1jZb5iak49+uzJN0S+sah31O8ZNSGoC3EBi9q4Ci4Oq0S11I8R8aIkHntMypC"
            + "3OMjMv5OqPPMF+HxfGtTO3iJPY0YSsMepEqfarSXFK4xO6o41XfvuORFkdPG2lDzzPjdntCQz9NN5Ly+J4WlPPrEXjtang4t4QJwv655wliHnF"
            + "QbXhrqEwRgvcX53+Ha4CoGgdsvBOfqF0mU9wMuBMa5IKhtrBGq+SuYj/jHqOFDQq84H4tfDsqqsziuV3ncAJbI2ovAjXjwQnMlszWCxN2RUWFp"
            + "h7spZUyLKFYufBpY601mYefILPHiNb1fVwrHOY8R7I3/kVvVpHm40ECSFsG+sytZJHqUH4KIHFImJBGRNj9gWFJ98DJxUU7LNhCfcaRoxGepNy"
            + "WYIfIXo92v5LjcdrGCBOOBSQMag2BvltqKduhiWNwWkTNnTas1oIPauySBjt5VBSKti9NRUJiRWl9cDoeebJ/hZgwWVNdeBk/7UyGz4EkRPzYs"
            + "6bJ11huf3kjPLU6r4Cykeqw+ZOPXMU2vzj5RFntNhVKZjRzpIp4ZpX3It7r1BHlbNlmLf8FBBt4LTzaxyTilOdomhAoUZ5J5iIVVz/3O/7F1Yf"
            + "I2TFgfHsLYEBxoN+LYhh43unSxKrobsp8q6H6lmHJ7DX/eiAwwTj6E83zNGHPzEGxhOf9uljWp/NvA5786DIb/mU8yLWqp9LCPmLOVUbLjpRfz"
            + "olc9YQPn2H/MWWLFp+UkdjwZDs4WKjqaGB1gt09OixWNCDMzEYHoNJFQieVmUgm50ktYDoKHSW1ToKsiWuTiINJn3khI/pMQ693GwB3pqipKhy"
            + "UT/4C39XF7dV3WCbElHfEGcNNUxMFbR4fw5b+2KpjUXr4LrxlEImH6QRgRAEOdK7xaXKtloePH/txaFg4jRAtsjHcdvTR6L52TtJGBjK6Y50MT"
            + "vOQ6D5NILigRnCKtD/lxhfNI3rHs08V/gyGs4rhnU7JVV7LJC8hLSdfP6gvPZIDU/ZDILhcNb+0ueGxxzbaDdd5GionfNMeEb4MJOdS7547gY/"
            + "AlHOJ0ZIDWS6QmmyzvvJQceWMp5J7SGSsiIYLoBebLt2brOCpcTCG4xo7Jda5tIo+4jktQ9bkxuFjEF1NptmiA2TA88XO60zu80HcyiYkPfa1x"
            + "JOgUxiVo7el7RZxOKGUtsJN0ksmTVpOpHsUxkLiEUjQwjhCn9KT4EYFfjfKwVQZ8DodrGIMplJ4+BJeXkJ+77uKD6wqd+tz8nvykkBgdCSoXl/"
            + "y+XrMq1Jn1GoYVr6kiQN5pO9h3eklPdbejCRISyY3kpUFcLHsqhwZKi40k1O2Yipx2P29EQA+E6QZBDEDXdrgvZbwnV+hjBA5SjyfHp0u+TkQs"
            + "t2acTNlwEXd8HafTHx2CN8cr/ga62MusYwFxtOouFu0hHmpONzKq3ZvTKC7F4P8N5KL7TGQg91thSombBlYdZssamKIC3gpOHRdAQEm4OZNhL6"
            + "fb5vpEi3oa7bQsFPGgGrsHYPx83aY8x4NwBxqQwlyIjzncZMUdNOGuWg9By60H5ghtME8wbA34JLJwBDHzQnlkG4aXmZzbgHHMxXMPTGu+x1NE"
            + "ZZs94LwoJFCgiOotwgDcsG8mg9pCAxXsbGwNHfMaejhakwSIuzCJRHbvz+Si5KqZEHy8bs70OmZsFmFc20KW93dLRLvMb5pX5iWPAy0PcRs8yZ"
            + "8avNBJ6P4s4889FyUfkl/OmXREOq9E07ttSn/yrszqa1WVbTaS6rf7Yx6UxH+QE1MYCMRG2jsF8xpP8vNRwT1MbsK+5gfTF1X36QKExIY/Kzls"
            + "ULyaK0GRrzLax3xDKPBSxYyMQ6OjRmJ8X6QeYdMqW0aVq0j3I4YLblmtJfL4c57Cv5lyNe7DQMLHGRlHDXxjqmLu5of2pIvasrq92Jpwhl4a9z"
            + "AJyBmBGA1ZelgyM35HacOVsQYECDd4dkcIVbjE63WFYyUaFhg+vMdTyOi9OyH0yOB5BqjBaAutc9CveG+CWYC6UfA6El/RuhiCaaeS16SwwBnn"
            + "LcJH0hPLlR9d+fhZx9nlzoaOf/uMw70BXtss42i8VqU0iSimI6Tmi83oFL3GdrTxkoYAaMlpIiBP51Pzj00ZcD2WZ0W2WG+9v21bwHxNQAyxAV"
            + "bfbu57lOhCC2x5AECJXR/4JElwcoz+0CIMFcPYB7qZ4YFJkOnXyp3SD9CUHtECvJsSFczJlPbaUjYmBWmpbiGAUumHa5L476Cb1crya7RcQ67x"
            + "GVbJnoek71I+w3zqw5leox9liFqrUY/UBapWcEWth6gKsSaGw6WnxgUb495DRPOKmnzGBoGGA+z3mLI4oRYhr+5ZkDM9h1SmRbyIQlR1Hkd0/P"
            + "bIS/xmO/CLdGbLQDFeu8c4ztA8R8dIYJv8pdGk3biuEP/iqBX1O41ti3DbFQ4LOJ6AwG1CYvGaD96uNNM5Ayl/EpztYVTGuwglTk1kESHP+A8Y"
            + "zgzYMCiDO9KuBg7iLwvnLTsZTwQoaLiTIAe2PIl481FTvVAIBABstHOZGsgMTFQcoAnM4ssfVkdAwOCe41lk2iUe54urrxYCtTJTKefX0VW9EP"
            + "bLpmVQRUh0Wz8Rv4MJnZrxd97LCcxdjF4Bh084skEbDIxqqxeIk5Yl0jDUIhFH8tXdKvE7L3SPsE4BFfWr44FN08CLnyEYpTO95sNwho/XN4po"
            + "QpAYFQFFxiAJ8q/HqHJ8q4UTEGraSt0Be78+kWS5lqBFswayA+9XRxvD+TgDr0ExeNBCYuqf1zGwlzYqnPMLRn119IglUlF2SxyfZWh8jvYqWh"
            + "vkFY51Eov/J5UqqMp8krikRsUPx3NpJA0B1MUY/wufMCa2dISL2u97gUsg+jetYby74epRyEBlsFlRXIN4EMMOmpgMlKd5xXI0XKI/4co7Luly"
            + "WZhxMZTePeMwWnudU8eW0LcHy50vdeVQvxfmhlf2O6gt73rSJOvWssCxTjAHi7wiYCGU9h03lqc32AO+d0ebd/DTO5knLYRYQhGI89SmjM3cl4"
            + "M7SzCapaBqsp0fW7jh1obQNF6ydFOO47K39f812bZUIz1tQymj+es8k17aCa7bXq5bHD7nYgzaAmgHqiIEePIS3Z2y9ZzXxq6SuCrSKUBTCvPB"
            + "sepKCfKbROoupraT9RtDtmhLlhwzSdy6Ts5erNLQ8grJffgCGWzgkJnSXhw1Og7QTAkXPigw2zUvl02zOPB8EE8MVOVU8I6RObQxe55ZJ9AFwA"
            + "FwBKip+6pphiOf+txZaBLSwUS0sBVFzHES/PqOABGNSMt19EgR8zpIC3TZad0YkbW4FxJr2F8nw0/sq4hICWzs5nvZOuHxLG9Aks9dUS8BI1PM"
            + "Z7/Vp4bEaRAV9jF0kyVLKUnZ4rMztsxns6E0SwbMGszbe7FGH7sT+xiM+LaW61l5woWlC9nwU87eWxIDHJS4uRIR/XLiWOuJ3cdug43yXEdIcI"
            + "fvQ0cD+9BV9wgVyVlNloVqQ2tFbIrYm3N6GWKFawRyzKRyvAI2NZnxOs688wnpQbP4CzH179ZkaNqsFEShhQZVzuMeC14n1PnTDLRMoB7BWCO8"
            + "yOrmP/F9eDtt0aj48brlMu+/EM4D5lwCMprjWza4U+29iN936AgaleHaLwJUQrDyd01GXhMHy+wFCNZkzz5JU09rINWIgOdiuGUP9vJ+Fg31KI"
            + "ykvKJ+9YuMxr9MPSaAGvv08s0NZZW2aDVedkIh8QYs8ZuSEpSW8oyhCaesoTAMoQTH/qcOMxhcjlTK+LXB5vQHf71Qs9ekqioqNfi2oNtkjChI"
            + "AejMqawkIDEgrcaMQcZEDW898kgoUowGYjT7i2yDVlzcbIbRmnDV+6Q30sKrcfclK1hWPiRqr6cQDiWgcj5JvImOBDz9g1ulGALs1UkMBFwxX8"
            + "oEzRAi7HvITbdDbV2Foz0EunYgGNnxgz/2ZzNzbuXw8JMXuZYyhRsTse6zXAyo5sDYlUZ3CICgltesmaocDEz3J/IICIPKV+q50MDhB8JdwuTk"
            + "dze5XGe3a+HFMOUko4ZDwJyPJwAXHriXpJerEmgLS8dkGqLMfAYqMsym3zmBJxkhT8c/9MAK5uTjeKQ1hv+bR/7Ecvu157KcvKBWGgzuHZ4xv0"
            + "IfkIfX9eOCHXU964+z1SGNgXAW2ldQD+hvGJMNBI4YA5ZokiPeVjGNFU1kR/xQBImGF0AIObtMhzoYGLQkb89RCFG9zbUXPbatpdu8mjrpWGOf"
            + "1LUMst/0cX0s8wW1AZWZgEhQwvndlndyttwcQ5zbITfhs7jOA1DP8/esXo725YnDt8BYhEulXnlVqoUsgIQIMXdCT6ZWHDYzz/6yDRZinKQih6"
            + "KMfM/LIQrJPxMbdcSYW3Qc4pL2C0QSKG450yjfQ8ffT9B0etseVtD2d81PEDHEP+EozCJZG0KtWPLpA1vMw9hupMgkVDIaGnRDaLXCL8ZaC3J6"
            + "dU3ws3GmGKXrbphCSgsrsleX1yQahaXjG+rV26SOltfNgsX9zcpajm8WDgEAvsP37s41uZYDf76KhdqvUh/jGB8DhQv2pZGqdqI4uCoGfsMLcd"
            + "xjXPjv9jtP2XAVX++7SCsXByKG4O7QcsKJTkdmRG36dCi4SZ+AFS5ITfFkTft5oJVWCOIPNjRV2DCy4U+VyTfpQvI5t3WOefER9lmjhqNFiawk"
            + "4XSmDTJRHuDQZIrsiR4n3ZV2GkTOdUZaYX9wP7Ytsh/4JL+VVabLk5qaatSzr6dwGkrRguCvpRaTBQsbPOgstjyXippmXsM4fG9d5sVvNmXoko"
            + "ghZ8TF1zOlCWGEnCWUeooSzMAefY6RsrLdO4tqrcQcr1MptqBj7VFj6UNstCvICktPBxbzlvcO3ox5uXqwaaEMi5GRnkb6d1DMhJuLnHQCTMIB"
            + "CvlX7t9EanQOQtWRIpk5BJ3C/sbkUJgNOK24LZGArVnzfkrInkAashYWoxsL0KLqAGshm4dC6KlrdvIgIDxEsQOM0WXcqaq80adou0DBrY/q8o"
            + "3piy4RE/fk2W0zNvdbSFJDr47l0Jc5n8gStoaxYy2adMqxGmRNQ02tS1IcHRHFCG2YJ5vxFDhIhySJBLuECttbum77xmdKyM4DlMmn6Kt9k/y7"
            + "5Z3xTYhjBDdg8gajSvHduyOX4t1yiFxeoHX4hOBwBfzqxpzmwvYucW4M5PBE6cEmECO/x9W9dA46MQbve7Z5Rin7YHg5s7p0+vawze3D4peZCh"
            + "4/VgKwUUFQKdCVoFpK+sRvCgi3WT20eSF+VKRUic9RntAyQJxLUHXV+F+6kc7Vcnh0dDkTi6yrPYm3KN4UvEovYm8z6VZpZOyQZ+bO9ULNz6aT"
            + "oZ2mt8Eivx2gm+HYZ9qkPjlCI4EIruB25jnAj8DNiEw6dpnnTii35sn4ezDaFjJ9i2DwxBwlH9GLKJQQVC9Xzm7dBXCblLv8/qSpJWwyxXl5hy"
            + "O9vyp3UlObd+HFSRrad0RhD2WZWxB/6c6Ee+hbIyP38jgZ8bTLBcm1a/4iAPDTUknRxYPbMxsVVV1EzuYyIwi/lOZa1bemhupWOywWccVr1I2w"
            + "FOV3n82JR4BSa4mNBW6OPa9r31Ggl+Y7UEBx8h8zQRbYWlHIptJ8MHIwbPrSrKWtYJCNEbgUPugZ/KqfMe1pVajD7FAe827a28+Pq50YJKP1rz"
            + "gBspZask1VY7ic0DL+NYUIBLs7iapt6pFbnzLD8dAw4Z/9EbR8i6SwloQkis/CRbSA4dtqex5pW43pDqbnGftCycBsYDAYnVWFisxG8FsBZxDp"
            + "/j5ygQx8XJxGrUNny7PE9FA4SSvZyJ0wwRlRqi2WyhA+WqnVBZCW+Lz921P7aXyu+TPoMQ4MQJghst8QX250XYxz3WW3M1jBO5NgI42J4I1dg/"
            + "/NVNolz5bDQlYMc89FUTJEZaliOAKVjG2SGH+wuSiigwoYdUfRSRO7++vxoETCmJztBZQaQSqPyB8gGWJdabJA+2+kaGoII9ytto4dze53z1mk"
            + "XqcGn8kIaIkz4DDXTltyHTZbypEekqsGCdoTEAuF+JfpyYZdCyBd6O53coBcpf5AOmBL0zGbAIMBM5HeF/xzdpVOZlVKZprz7AMAqDakTSnfXj"
            + "JRW5n0WELXuu5yj5312jn4krOJoEaJGqClxdMPiCNhcPBZcC9TyA3gHwM01GaKD9EK3C9yIXlvWIdjZDUqs6F6bGU9WDI+y1Cv6C2Z46RhmQM/"
            + "cLVgSUSvwb0shNi1l4ceribYD7TSxCd77CdBnXG7/7UudcsjVa66rkwuVpJqiuMlIJ4TMA4xQeuKDrnC+kUPzHgsojsoy8/T26mzRg0iksMVPB"
            + "ajI1ryxfwpztKSkmt1qnUyTi3H+svRQsIzMlHr1bJpaK+RybhB1D7GnwX5cLaFePKmA+cTANUY/FsXZjRXYAzE2HodkeJapOCrmRqMVpjtJYTE"
            + "GbPxXZAVRTwj+NtUmX1vNlPAIvuEXHF0e8LW5dvFxfXD3EJ5kwkQRMxLmuKslvHjmrDg3srfxbwDQy9Q05I2QQplPVyN1oxZUVdN5/gCY+8wGc"
            + "BKjW6k/cAb2EgsVrA6iSYbCPh8oAUcLMeO/LmQFt8Nypcy0RqH25Ny8EKHTrHfIGtnTzMDwZP8hGLYAGvgPuRE/rNmQInXgwCZw9yu3nbQpNEo"
            + "ikJgQ5CYAD1+u9aPkn688SUyDPLtwzfNooNOVkpHPLFHmNZtbgyF3Lzlvdi+C71MxosNFx+3Bzw3mW3geQDotnwLIP8hl3PkQuB6ERCwAfouge"
            + "YsyhYaZ7wTYyVYVRWkEGQMIfEGLebBTuNwDKWfEoYURWft6REaHNVWt14tHoT9xIYc/hcfzzR/yZn97AQDNVP7R+qba4TsTyU76p3Ys0U+yNHG"
            + "nvd3pXfrJDz5gyIDN+bA1dSkQaYEOcyCAVGTg1lw0gafZdz+bQqYAd6B3ccr8r8uusQjLeE/v1o3RVEzMo6qg4v6edKUu6Hf+KmbURU6Ayz3Rl"
            + "1BB3Ribx1nIpI05e6KCMBJG304XIz0h6StgIux5NguNcXBnufuR0Uofo2ef5iK9wVlVKxamQS3THXuG/f+XEatuhWcOFgYKBIoEmTBN9kgYMgd"
            + "AoMw8jKJvX0sOoCelpwr14OqeATTxYV8rWyx8Y5MnkSVOHWXgUW+BnOQCYqJ0EQTzxTMCPEbCONtQNSqvt+jziLtmtDoRzBY5x48N47iCRzs0H"
            + "e5TLdnVmxiBTEgchfNI/WdbdGj8kM2606SUpKUpctS73O6APqAGq+Qsl6eStcx4pnpzOfsErjrzMHCSuKrod1zLJ6mV0dhfZg0h8zyh2Hd0+l7"
            + "Pz9o8Q79nNSGfYxopYhOYS0UaEdYvIZwYSBcdue/KWj95eUUB49kQk36XYGiAnwPTrO5kDbGMO2+gmHTikVozWTJkogGqSaoN6tBA3+ZQ4jZpc"
            + "uup+rJDiSvkjJA4MXdLwfdPW0B5a/6r7sXYY/eyfvSTYqicRBqvSH3XGn9YJ5qJCRIL2Mu0kDycEwd+MccYbZ2WO0GAMymbM1cMR/krMlYrujJ"
            + "Fl25+RY2iwKQAXMbRqWyDaLw2iJUkatAh5HphY4NW8808N6rqSqrimGmEAPzkvEgXUx0bDHdvowxGvC/AsoQIykfWXgQ5IH/FdzKBoOsVEFokK"
            + "it26jqhuqKCHPAPoZspWBiwg2lbHHw7situ9WDeQjvcZJCbZmT0xLpRRBZyV3Pg4qoms4HCGnbjeWx4ZfpRVghxV7gccHE2CgZY+2Hs8dqOz5f"
            + "l7bToDTz/VSxzvCveZSXeFiNWyo54o1MsGC40W6ZIVQaaxcHdUm5q+2YZmhYQBJ01hq+YqP0PvaJZxrOAMXb+DL+yFij/i/GXoYDTCId4Hn80v"
            + "1kzySi+AMJP8pNCzTUbPSEsO7VOaJ94rJRYLCE+rtYDP8rUcSQhnQC3knJoS75JaD1edh1m6MmZX9rFMVBQCa7qTntPL9vRmzSTH1ZLEJnlzf7"
            + "oW2p0X64m8QP+6Xn7TwXrwx77EXYyZqTjJUb9Forl9ZNt3ReY6CMFRVdGzwJKB3EkSd+sqrMbYYsmIX1NBaIOZVqWpiIy24+JTGGb1zd22Dvki"
            + "BIgVdyTn1tvaEznAmwH8K2WCwB7udWLb20tvF2mly4F7Yqy0eD/+7ZyjvVO4gEN8jVglwe1TQNihegwy3R+w8tk8BE/kL0ravodTCwex9M2bKJ"
            + "IvEhlvAmorsKHkD6o6vsZqq8s/nKqKOrHAkuNlxXkHH8A75rlQYTrNUCB+syuptFZoD5PVT5Q7EZ4vJNNYqwJgl7QbAwBbBikEzM0TgK7W37jF"
            + "xV/Kx1da27ZwiQeTB+g6rEBCD6x0aeL1A7JVcxMVWkKRIRq8RN4EJInNV56MmbgbVSKlGvpSm4L626+241c5r0ZqItvUTkX2uGKCpLhv3kkWhl"
            + "u4z7MBAfW2FUiW/87tCXglGJp5ljLgktflaE+fOLc/0c2XDrVNFHicx0iCfLcxrd+quYxUQdXzAJ5263ygns/nhiO/oLHM2EtJ/pjuZwL2MzrB"
            + "9FJ7Y2QY06XU8K5KV3Us7AYgJUJdGB41FctE+U5wSWsQDJjR7UBs+e9qB7Lx9pqWTOlnRYIXSnBxr0yfRVWSc5Gqm7iwIXKsfkKf2kcP/eepHB"
            + "ilW/K+j7QdFOQ4gWpYeP1uwjDnGUrYsxeoWE18a1ONX+T8GHNNDv3lZWdzY3cyHoXbibxjHibkda311Ho+XTwOtzKnbd6hzfB97bmVCVFMjOyZ"
            + "Q6GFqQUibTOz+GXHKopgI+/ZQJbZl9xg9Pr2CAav06swquHqnzyAHtj10bZV6sLa5KMIv0obR+aGfGL7cJPIQvtqZScRKEyJx4EDaKwNeXJRga"
            + "ijXda49GrfJUsmAaFoUqqIrPpD3rPqT8LgY2GRwuoITtknTAFlPLsFSuL0BZ+Jr6J2brrKbH3LZRZTXM9/ywXHdg8vGCiKgIXeXXSR0mlJL4zg"
            + "zwQiNqQoWPaGOAHbPJjb1M5M773nCffYe/jIJJ0an9UKupEIWsJ1iiSrWTgdQ5DORDr/c0efFgyx6jh/n3TOk4dnlc9RgQ7QebdIfICj5hG+1P"
            + "a2Mt15sdaq56N/wc1hEcY76ksaIpLCIvBihvwodRVF2JehCNiLa84j1AQjMNCAA2ABFBru2UPP3wc6MJmfqwdYjli2RKKgB4zlSXTN/kOeV1DH"
            + "M1O2MLOcEzNUQO/9542LhXgAQhFRPQZH4doFwhxMWUkY+zlLUEX5ls/O1AlUYZAu0+JIsNuWD9xcNajApTJr3iaPXzAKjPYwi06eO7rjIL9HXm"
            + "qmE00tisCe3EkYjyot9wKjDvWQ9527CaUeoSLpDfy1a4OA0zAuhMChIuW3hfFcBwGUvxUGpFxZD9S6a7fJN9S0yPWmFrK0V8vRTPmrFYZc/rLg"
            + "NQA5BRSRBbNbcbCDHtglQNro/P9gysr8KRx74pIia8oCkow+Jb3l7jfSCO2U+nTj6RIb4nIKA99qIdFTjwFBJVOCbEQPQAdkZYAIAlM5Ssq465"
            + "akcyMyq8cr2pUsha8DgJtjkmRK4PB/RMZnwNVNR1GSpi1sUvT7yJiAa6qAiIOCYfHmmuTo2MrtsEIC7MZnIx3bH2l9SPBAHgbJBrmLv5lvkIAB"
            + "E/b84FTxsvkfWhZPV1fQmdLS1hMwsQ6Mh1aH3lasmM8tQYPVFTmmPTGTGFyPHZIx+/e8nOhR6s0apNhgAeSfcR8achHs7lF8f/mC1eMhnckm1u"
            + "aPawJ+b/S4hweWvAwN7KgUfVIYqULeeAMqwJ/e6ueO01bdRRhOAwijCKtlH62sWTiNinFnkA4HxLx0xag7d/DJWKSJ0xMFe5kuWFKPJfbYEjKW"
            + "yaRRLecAv9kgi7mnY0VNCWzqg/rsglcRZmgYntEv+1dKFOgft1zoI6LqxXU2U/0r61MXM2qujFEgh8ZjsCPcb6KgWZgHphA5GczQL/CVzTkbN7"
            + "vmA/aaBGoFVpiNrQaV2SLkXqksifu2ET2+FaC30ub1Mc6ADLVD24qMKE6w3rYSFIX8DQb6hUD7s5orjyooe4J0UiLepNQgBs349JLqo/UUp/Aw"
            + "eelpofC2i2Bfx0xV9yGfthrwyDTRbfRXNvRx0mZioj/cgGpQa5kqgdAv8CYYzsNOJpUpsqtkb7Q35pjuiYQkQM4I2eF37ENGvVgqNspNbV6Gwt"
            + "nM/fwf8ghIGymlP1N77Ay6Ov2PxxAYj3RC4ddetjM8dSLHNGLiUghNaRRpSwhNka0B4U8mpeqLwVwWZxDeOkiad5INcTujMD95814YeTIk4aqI"
            + "eapTv502BSyNuUEnBLU4OZKtHFEHuUDpzkATivO/Cc6wl1ydfRqtypcpWBXWRrXTgc/fMv3u9kXbCMargZCHTNEPN3MYw3T8vOB5/wsMtE/Ev5"
            + "ghmdHiAXr55fmzshZ3HfNnp/HucDFY/WIumXgL9N2ne95Dotb/6nQBsGQEvIlsISMyj+cT4KT/2SiPzIPJ/e19HBs0hkdjg4zT0ELAP+L28GpU"
            + "wnWThGK0iwgawCJCC5vjQ65eg8lkJE7VFdeTRWFMJC4pBe0o1q8qBMniDa8BDirHuAHI4gA/QFqgrOpAAedRbu2aRphTEO9qZi8abhGbiD6LqJ"
            + "vupvNUEuy5MZqAB+wE5npewiPodw0dyT9AyGg5O8efxwF181C/H9NrUzRG0CMVKrF3UmLDnkL4Nwnzof5gOwHYUK9rPODX2OqoL3S1wgmZPshb"
            + "NMq4q0lhbVah3Xsrdo/3DuDxXnTZtjh3VdvAxKmoJkJqMgoxVtPSqAv4prCCafwPggV9bVjNXnCiu94Olj80Fp1PrknJtim7P4I8eHYZode0PO"
            + "TbuwwxO/oyZySNwCXlhPLxIQAMkCw5NikrffTblwPCIhFWNTxa94lcWpZxMw9JmFjlqjgYuAo1J/Y8xJpFP5YMuQfMThRv3j3eBSLRPtosJKZ+"
            + "Go0LZClC4obpJ0leKwKHSUt9vRIHMVyC5kCQgGxRpvljvogvHQhRWoAwKdpwKnfHRCvdBDgRfd3Zmj82muIQ9P04F5qMaRyXpaBhYaOBcgtd0q"
            + "iq+NLqmXqUUNXCh6YWQEZb9iloNiRVC1ejLALqjNTBmcYiu66JUkwX/BmgxQqqv4+RGuN0ajTD4uLNTMfPYyMBaR6S0mzEiS5s8h5Stp+X9m08"
            + "yPqsAT1DsDO2Zo7ykQ/fxwbekkeaRqHibz09gEn1RV1ah1YfRKfrHn8x3wXKS1MEJjZgWJcNSkqFsgvj6njKrJ/QMjJNdT9gQEHAE2rhNo0jTI"
            + "J82v5KEch+yuzy2BoTR1DH/4NtWnrea/h7+4ibq2vTBZzqCvpa05UC0ofiB1cKB4vuDBStym8SNmj6lSSEAKKn0lndoqrvtvTgQQ4zYRSBi4rR"
            + "IcQ67Do0sqoWswfSVdBQYHEmKLvqOAUn8hkL+1wz8uQhw9yAeidqUCNKV5hHFNy5Ug1fI8OxmJRnXKxFUdQBlfCWIu/0YIh3Wg+OsRFf/VzSyZ"
            + "CQZenw6kfo63JjVArW8dZjg8megef+4fvvcPEAJhtS3M3WNMdaVFlMtPN6v7vwbDtmEj+10iUYaghcXdhs8LLxAdw78yibKhb84MVYRLkKKT4J"
            + "Pwbr+hGuNgOQ76edcnGuKD5lRP8UI1TjbZqudiG+a2IBcfzpQLoc4cPMJ8ntD62jAV5H+ebWNecnpiBYNpolmsQffvecM3Jt28jDF554ngDhkj"
            + "ml/D2fYm7/4HLLhB0gUA1YWyWAR19WwbfjkeOYJ4Moahmk3j1GwFCxfUuv5sAi6RoOtd3NoAkv+FCFFWBCa/2KpE/PQ/hDMGiYpQ+ZpViAbWDB"
            + "fI243pVw/f+ifBxhqGpzdH2HxmFwfKyhlzNb4WgJeojSH40qPbvhGC2uGXmD2uuMO2DxiIqErgal6buZrp2v/H2lktN0mEf6Joq0kZUPd+4VTD"
            + "Ws2767mkQCpi0tp8rc1UW2c/oNYeB5DYhE5F49928vyxClnhTwM69WPCJj0rSR6JgKENH9yTpRK7aXFBU/r5gBYsgdPQvkI7cffwpJOetTTXXe"
            + "eQTsWlZ/Kg1HsuFSfHjQ8z4qjAJfruSGLxFiYPaB6t1VBPAb/YtX0sJF/w9YhAvn4mzzLhRAU5m3EoyHk5+7f9WOhI6EBME2855102/jal9M58"
            + "pKvrz1Juaez2kVXh+kSgXD9I3BmvWLkqIvakIXFiC6cbF8rpdjKSk7vvznWjynOkwJiE7Soa/xcSy0Gy7ADDJcyHRZTVLaivCp8eDIPTpE7ZBc"
            + "JB+3HVKwRDiHRIcY8SymSEpPQuP8f058Mx5cvxF9iSzv9i5Cgdfr4LHHFIZO1SmWhORrCkfG8EIs042iXOk88KNVOXro0g1nVWMSM/ElgT8EDb"
            + "2PAOzBa5RVU65PwxzutHhvrJhhWRnCxBHJVllOp9sFrEtQ7CKpG1MWcZcaTP49Bov5iN/7kmx+gAawl88FgMO0bUxyF7RFTkIOoMPSsVcph09Z"
            + "L5amTNRwJpW/TcZuN7VbJYwLR6ApOMF8CoeIxiEW5a2h4LZsaCxsYcqOIESPajF0kqgRMY+zgm7xAGh6BunJmk3CoadLk3EcT4ag8fmpxVkrHF"
            + "jnnhnQ+wkE2KjTN7jUDNmkQ1QDAf/M6+A/uWNmukRoX9gdkVbHWXlND3yXtpKQPZ0pTFIrEd5kP5u5Lu6+Zr8n0LNhJMX6utfNJpOvAbIu/+tk"
            + "OAmt3vkGY9wZijv8hMVpt/VjRglI5MmZoohbQRJHhzR2AwQ5ZQBlpCi4u6FBDuPC2WX/ORL0vaoxn7gx92R34jk6TlrHgKrR1Z4GJXkLQptGPe"
            + "XHMMQfYlrQAhv8KqwJBjqK7MdjJZ8Zuj0dNA0S1/TQsIBK9rxDSxITO44BTTv78ToGMilJ6C4PYYq1dkJCF5bfC13zVF8Sgcd1gD1SIKPzNkVd"
            + "JHXW4uQR6DaBzx9X/f/Hf3RRJ+go4jTwEOIWgsDJ+LItIvIKb+yhLVvS/4jTph4KppbvSMKtXPQG+5u/nPDuJYKQ/qcEo60Svynyn4el7cHQMW"
            + "SiSEd0Br0ssilN5MQDAHnMDvIZWYc0pf6Lf/c8Oinhw6ad2aL5FrEDgXbiU43lPRTWGyGMJJBMvyYLxr67JCJ8bsBm4GsE5pm5oEMWX8aIsOMB"
            + "MegKuzChfhcO9vZAmbUfRUv6GxhdvlJSis31qWDyohk+jwCXIVIQBxkzcCUEla9mAuVNQRz1zwzWbkLxxShS/zNMHDuZx+ISiyMbQeVjtCV9ys"
            + "1XRAHjV38dlwH9uVczSewW7Uch4vrks4OXpkbH/GYgtICI5qSz6EeYTFRhvFgfcib0vUHMK/wRph9FMyllbB0lk0DhJtyUIFvofGxMb6cWZfO7"
            + "GAtSG1ijiASDgYiO6EXJhhM7tgJMataDqwv0F29CGCvCQZZ4Veh8FACGLWVNPr3rDaH1zqT5Lr9z/qmyAtNt0UO6VUDbvj/qLD9j9IcpaQj6hw"
            + "wZpBesRWP4be2SKIZA0iOZFeObI+zK3EiZvI2b6+C7zoahLEfX3hSjLHy6VTiY1AoZcmJvMNcwFLC06Xqizij8FVqGVs5sUy5I8l7pFJBsHP47"
            + "86XMGpnsXfNYX8pjLLq+F0862XgW5BowGnwqAeClGkz0ujIoEc04h0ZXeYUMD6a75yb0/0SxOhvXwqVCvafF4hh6dXMl2ql4gADeIkiT9VDW5f"
            + "U84hVhGmGAEkxI6KZ+z4gyJvsEZV5kOe4kNvsZwRBfF8VgnV4hf+uqQeuN2bEd96982YYsSKqebmLWUtChlmVYPoFjuAgisG/Yf08iDk/N4e1c"
            + "9pzMIkF2dXiDqHwUTg5qegPXrXT3HzG5yDaIvGLCTCT8EzLlNQ7h5FjQ0xOSRYBBA9LezcOVbNuBZysuKEbD5fRgni6wJSWljBnkWzQujP3KvR"
            + "60BBHZi8MvUXPZWKFgCMuk9hrOgRciXfJ0gt8Y+FeJ0HwBExZDKD1nLcfqL13ZAmjrbqGlU4jZTUW6ZgFuHIClK45J2JP+FhNJ6f6KWe7bXxKX"
            + "q7BlBKh1X227sHBolEOr+Ja4duW1wvmD4EqNuQBJ09axnyZveCSxLiP+UaVSRlTVPfktnWe9z6NsqWQJ+UOfsYtiEA8focwywoQ7qjZ5mZOX8K"
            + "ylCKe0JLH/XC5BgE8ESCyz/cWQVqsexeU/xtHyFMeq42oe54vCBodLuzccIS0FVwbZynU2rZEx1tOOPY7uQHX0Ufl0cjCV7lFyMVlP2XBAkbew"
            + "I8BZ9vPY4+XnFn0cXWrOWXPIDBK1XRES0ckFmZx6lVcm2SfQ7vm5relBOwW/OBzodcVKegNEaL41YuCDjLscc5yP6AEfMJZRTaDI3VeMsBH/ex"
            + "DxmwNJ77WZZBlLZiGzI7NIEJlO73AItqeySACTNgSZy/24aJUNA/VE3W4eCWxxzUL/tW0jDy72f62p0LsmKPlgWs8bkk1/krPLlHiAaU7Zl0ao"
            + "M1I+IwfNljegHGWg9XKwtjgpn+Yb5et8zYAqdPHPjzwu6NcedT4Br041+XuYg/ZPSQ+JFCivvg+IMRmeiq9Ip0De/wF1ovTocnpEC7RYSAOdhx"
            + "kzLI05njI6UK8v+4CmQqr3Hq/WP7qB2lUa0Oz7tT6T1hvS1fRfQdRubIK7zhO+JVRltZzNePY/CSuZwWbBYHsI2gvKA74SLX2rBhxXMCRD405I"
            + "0a41TUR7YdEN17Dmav1di3c+pIVgQxkoBiaMB64hgTRvrJI8Mgu+GD5SODtLE08xaT+tZvjgPsz3Yk31DPMvKBckpCe0JouGRwIVgCkmGGrDdz"
            + "DQCMLIbb8na7Uq8UaXPNyZ/ct4L4cD3SsQHYXcKw4XFM0esjN9RI4vmax2dtIXvpZDGgQV9JalsER64WT6OUEVfG2Kum06x6GCAjut56q4kpl4"
            + "4ip4aDDL2ccitKRn6noMVvJNYVUKeZqQI9pcHnpWZdOiPWlpCAwTLakEkCcOp52KJ8lmbKoSq5rWw562yNg2yB6EL0gXLrdOmGBeSjy3ol+ZJt"
            + "1GSEWB0uqT71F20Oby/A/jM1hiaZGen+t6H786aw7AU6xgttf4a8PrSvyAXYmTzRSsEilykmYxerVQuAka5CFD2CplJnGXrgd7bv/4e4bI4FMe"
            + "4kl3i8WVi6jef6MDiKiKqYIZW0WF2Q3ABS7jVP3bHN6qf8nnB5EbE8akd7KgauYF1/gG8z/2We9fl2G4EU56PGz3eaW1fsaQAqfKEQcUp/2LCw"
            + "tKUPP/VatEAXEY6yKOr4ycTxW+o99yquBYvwGP0QMnL4Ode1DL2T0aAMIXv3zqkJhSH1VziiTQvF0VpJXyzIJIhxx4vK7gD7Adx4lJUeH3tgIJ"
            + "fPQWj9cD0sRBeVHI+lbpxGGOEBBpqpxT6H2ILJa3ckXLokxcRDQecIiSSk2oKOTK7JU7CPiqYFENHft50WDitgNzDaYuv5prwPmoMY6h1DpQBG"
            + "NE3twm92cFlDa+iLVneQltRGj13x3fIeC6E6nBdz+TmUVVreWhmus2hQEigs7cGTBDAcT9/kylOWzWPFZDzVkCVJirCZzrbGi7eldpxktfvD5m"
            + "ALUnrjTrTpkMPVCYTwIhEbBYe/8Iyvkukj6CyeDnhnocl+0ZTcyUeYDbrxKg1RF+rW02OfeCvr9yANpF2AFEjvFcTwvuYX2tg2hc3JQC/ghZSv"
            + "KmFrr4OmovR6sTQNfB69VBSo1QACWgy9QohVrbMJSGMlpw45QO3dZEZ45xOMh9K2LpYdclvE2loYSX/Rqem1sgIEJlMRyPUzt70BXMg98OmeAq"
            + "lNVdZwZFtSORN0GMVMQKKWI2Q7gtUWxDDTl45/hQRnS1VwvKks3HOH2ocI7OVGsgVOjL9Y3QKGosB1GAh25ymZAJDZcvozdl+5OZ24CdlsT7hV"
            + "aqBFKlRhMb6Pr9RD4jg8Xe9kXxnt4ag99rzXDnSaQF9Z2yeFuiSa5KikIo41qjj1BeHlDokjo2lCiAX98AT9Yz7bIS8+9FtQHC95KE5ZH8npfz"
            + "kqnK10SfOrO/F9BPtchp8E095Q/kH0pbS69Kpl8DaZhwVbdKMO0wIyMidDnS+Ahhn48KDkMJdsKleWQf59dZFlAWtl+vtjpfKHS6U1h61Tk4B6"
            + "rQ17U1iSZ3JvYnxcFSDR4L7qxDr9sCYns/NnxRKajlEvoZcd+ZsZbyqMd9e7gmH254JZP/AD/SzFBgCCxEU6qmsGHMOVYFusDrrq79EJSafVct"
            + "rHKDdEdMwQicfzY6Dkb2x/QTxR21VE+nicn8EXwtsKDlqenJIe1Uhs0p3rsBWj+3gOpfHfohxeWhUPELDE8Jv0FmtDx0gUbGU6ptkgHRd2oAAJ"
            + "BSgRnou1FiFqj5eLrXqJiI7XGQCUaRVnEzLxpg8+uvh+Gc3dz95kL/4HK538LBWugDJBKdHol19rgI1vE2wZN6sYgTsLujCIeFIV6BuYQDdbrS"
            + "4IkZQFXthqq9i6S4nQrGvoW+HFROljabRkxfU5bGJ7DQN+mMv7v60a9MlYBYmoACCi0+BUV7CK3J4S2qls+mHepZJw45hmDU/q5412H3zmIiO7"
            + "3x8adgZ56eVGOy2dAuaQ09jfiXm37dlITcn9vUnBSgfBNSgBMGVUDhypoA1o1xIwnLZjextRUCvWR//jeaMg4vwOk0R3otl7k+3tu5AIrCDHcE"
            + "iCRCiH3Wr/1GX+1LoedFwO8RU9xRWN53MdqCbltHbxKd+Dio3FV6pinzTfwrMX7yXSj+UxggMGzkDpf7TSEHixTOjjBcdZRIqebb4gEqCDyFwY"
            + "HOzqQF6lgt9BUfQE5yJE4+x+CK15U86bBeU78+MAGG9aaL+HQwr5sDJPCMdXDTVFrIAyhADf6tQCbLARysNg7CNBYBnCCnrdqnYfcCKhlC/QNa"
            + "Cy5R4cUVACjiyxQhHcMceXzPKgmIj/gWyhGMi4yVSHYty/w3cAS96Et+kxCiS6zSnziuz25YsgjCpjijt11bfWO7tKz7E/jBxMu3AkY+uJkR1Q"
            + "o3hyr9KCm63Uuih2BaN7mDeI5ktwVwbMkAbX+qHssACGDBHCx0Gkqsn2ATsoLBimV9PKLu4AnpKQ8bzRf1odnkAiGHGBp83KWiB4TjP/tsdXIQ"
            + "tOoILc5VLySHp3Ur49kLu0TAaX+dG+VeUYn8hjWBq+MU5E4YA42odWx5v1odZPiEj8n+F9kwZKCNst9OaeXB6lZfJQKArh0/tIsZBFEFQ5Ut1R"
            + "89UKCWhWDLrmhgb8G1oTvi/JqVRSYoy3CFqpDQi8XcxGbO336ii5G0HZY4MRnCKVCvJwkKt5K2t3w8pnfEzIDpU7eRS1dko6YruiCyQ1lPq1A1"
            + "OCSc7pTlCyP845BkPKY9HT4sBsEre85stcKGgsMJv0t/M6Z0yNh6qr2zGIwGpkWTRhg6CAiFGa80AP8aN6elaFTCXGg1h7+pVda62oUhT3XXAo"
            + "zegdGRTXTT4pxX+BMtWwIj/4cHbahSsDJyAaOA9kajGf4O8gM7E55hoLYKTlm+hqmNVThlvHD9M0CoLDZb4OGVexyf8OlxYUItzUCTyvBxibUq"
            + "Pfn/KIr7z/Nt5CuzEyb3OAuDAumZ6s4GVEB+Q9jlwwiGjZaDO6Qu9zqw+x/ZtaIxOqZunBAan41RQKBi3U6fWbeAzdM9mHduTagbwZBR8HDsgL"
            + "fgGyj4FSPVjE+TdmACGSfbE0mPQdEkbaPu9eShb0ZjNnvb4e/7GXVrf7W3MEeZOV/xADA5HRcRk2cCZtetmyymvfMblfmMRaM49Z91Afaa2Mmy"
            + "QWoMPzXDHu/kPNi2axoqc92J7bEnEtkO6MXcq4F0Im3Zolkvj5xg/cACTZ9QvGRuGi22wPk4Z9FjJOsklqAIc3LvTdH2QJgkkWXPMeV1hpGjpq"
            + "Lc0JCCg0fKinnCtz1jA7Yle7RBpmrPFoO6fwJCIJBltVCGpLhhhQ8oKemk4E/ZxjzxsPky3CD+t3i9QLBJ/MypEiH0iQ+nD6BZmkS0EcWYrQ4y"
            + "WSG4GyF94QuCQbfTlefnQdJ5KMgL/FmjuIo3xJslZBK3ixIMCWoptVwImhEbKuKUv1asYBeH+xHWl8hDJWtQj6J4B0IEtHefz8g9Kvg3ONAFB1"
            + "E7NLuUHiD69YMUvQx/kq416y4MrRK/iyQtnc1W+Yhqpgb1bHccbOpltCaw9hvYX/VKvOti+nWU6pt6QGi5tWq55f/jL9cyIIhdCWFC5d7lp+sP"
            + "EoMfYdrM2dNqEIJDUIk2KTfMy+wYuTzj+YPSGht4g3qPOvVkemaXX5Tb1NEEfWI1UJT8Bi/ZgJYcJ1S44Gf6OVBQO2SjoCyK9wfQZBXOU4ll9m"
            + "9IFHJ8jNougjgzi7R8smXZAjk2w4qTlCnPxECpErrTdvjboKTJECAJFqa+xjBvLirbIw5gjzmONZ+QxJm13o4iOCdUP6XrHTU1Nn6uts+lYmVe"
            + "91HxLUAUM5KR/LcKL2eSAYSSft9IgoqFdyqKkEw0TtYz859hh3EqlaUIOcDAmQOn2Eeuxxaq5HaYzoeFc4oqUTImgKCyUH0qaYnMuKdFwdpOWc"
            + "MhWIsCZlHSdU2jI1CTf92PkAhcsrmGSF6JY6JEiRhgw94X7fPiCkY1FNK7G9PIsIDiKNAc0vevLtSsvzrq14Fwu5tapKhoOqsmsI4Eus/ICFDJ"
            + "K0WJRxWIlzyMyzgfEDXgUcLIR/WwKA0ToveAWACxIKyqUxvy+uRe6iZ4M2iY/Olo7edQGZmfIKdq3aswznVkLn+7C0om2cDRkYCiEMjUqYcgUw"
            + "gVuFkPnA17wkSppmrWeSvBURRFkTG1P+cDu82QB9WJyKcFqnrA7qHp861w/LTi8hFoPgAQp6gLRFW50XCCsmO0xHEUdJ9UD1sEAhRWLinNC+OM"
            + "QWrSW4qIiYYmpUpQTMIHA9XJkSc95mCCbDTU5UJiBot7sRE5opflLti003GiTLefObXSFEdik7jvndrG1rI/VmDGcSiAs4HKNOjXogvWPd4cic"
            + "ajXvkdxwdLVgxZOTZ3RahiV2Ro5X/IQ5D2VN/CksZSBtWx2ScYHJRamZqkjfS7OKN0yW9RS5X2rGkvcPcKCfiGbZNeHCtux7QPcTTGYtwGgroN"
            + "KFLwjwnEW4795yQ6oGzFl2uyGixSfwMq/28/spCdRZRJCqrxPMskbtCJ83RyRx1wA8kNEtwCZBVCx8KEFiZ+qxvJhMAl2A8aMios5ESc+vYKne"
            + "sGP2e94MSR/QvbIeUy2fF8LdneecSCDqu4Vd2OturoqFj880c8QbJTJ8Z5g6Q59N8yXd2oB7mhl3i05/KgNUhI5bgfHERedS34/CtTz7gN1z8t"
            + "zKqfG0QKrAxI4TebUD6pN4Ej0XmpX1iFg+6xf0lBnBwPbaef9KyBsURMxi7TlJ6DfJBmCcOMuEUBatr/HtuhKXMLLTV4yT3ZV4rAYJPol7bh0F"
            + "eV27S+S9N/msgTURe8UX9+3OmMH8OfpLI73QTTujDdSj/pKmNXXWda+NRw+GCESLWfVD4hp6yR9zGKhXpqcnDRl1OxmdNwDegZekZ7AEfsjUNh"
            + "3Ii1BFqN0f0/IoYZoaEniTNNPYD0haxRkZkkGJkIcl6LB3M76N6TXua4UVDGwwf13H4YdrhI9mI5QE5zcAofmKHqdSrH1tkEzu9ZEI2KC0Mq/t"
            + "XUudbWGx96WgE0jG3abhe5kxb7jHq3F8Kum41fWZ6ah5mBwDlS+Ka34eYnLIMQn0nJyRYs6FqL5yw2QSFrB1VdJWHLBehm3s9Dbsr+oDAkLkW2"
            + "EKlyWMN1snqx0v7FaQf+GyJ/zMbodnffZ3slA2WvMDDCwKvWa4u6yq3yUAgIOoO1QaPMRYEPUJJzoDyb1ewH6gkN/wV5HujeyQ3VPYu8cjEKNY"
            + "te4jFlcOo7NDDIUT6nUEal3rPzjwkOdoMDYwihLADOi1psgJwkMq5/EP8hFRcJ733ytleYt+JZOXA+LH9DYTeJAOyv9WNCzIJnNFzfAzlA5SFB"
            + "eZ6Is+fHrZZvGgabIGdXFjp0ZNhM4dKQfkQS/a/iMPAXhEE2zXzCKn4Z+24ShG5lsX8Ks9wICeVJ61P+ssqzYZnAsh7/ILKZkN2JLAfeR3TWJn"
            + "CIwGTq67PQZT3gaqZ58HsQVH8IXsRXqHVyw8aIJQuA4mqV7LR2cB27k5VjXyr1WjEwRpvsOECoOphjvtckckH/H2JfAV8nF6eqsYLBA4EJLmhB"
            + "XyZIciNKFWYiE+dnvnPgHRUjvZUYIc+lLvkXHH/+/1xYIxflTofjAEySTC0NSkIH7ZUdYcBjMCeFYqz+BwuOiRUURBMAILvpzTMoQg/6zQuyR5"
            + "cgWNFJKTgHvwZi6PonqkGiHdffcO8Qpgbs5Qn0H7GShOKeJgmoE35LWQa/xwgYFpAM/xpb7xxuQ0sDoZgRGXaJDo9aqEIi9XACZQqV0HcpQ4+M"
            + "2mcZ2k1QcXiJ/qSbIqLQKInfoWoE15jb+jR0eCA5WVPbGMhF0rAEpYkPZH6taAAKTr+3bZsHoFis+mEdnTUGJoXJ4PjQldeiAlPdfvJpDRuPri"
            + "5DkGNWRMiHWtkBUw6EM0ylUurtQNgT/5BFHCuSp9KmwJU2Ws6xZ7TOIuYNBpymwggTefxUf9/Pue/6jBqmPcq2ODCOt7n9vbMijs+PBS0Cllhi"
            + "QY9QsSL+i6QE86V7+4bIxt4bW/lqgUnZ6cGk4SEJZkkKwjPPN9riXROZQ3rNhrEb0araY/8Jre5WMYuu4plH6zwrfuoZPWpK0QpSWLBm2ZqhcG"
            + "7PRKnMbdNO47sm4HBQI38fW3bnPb9+COJJ4JIme/7JFMbbnJVkpXLNA0JwfqS/WKKc7+kj9we+XiKXgjK/KK491TaS5w/cr+haH5dvlhRObpR1"
            + "Sp7kmoYeNGTZEYKR3KvJe4v5lXcNg+wGMnFbCU7K5GnlwWnd9YXJKnQU6rY6CeLbOLw/GRnLH9QdyLwHuVD2HyEBfyKgSG9V5A6mMhqo0sZNkq"
            + "8qkHo9zMF/9/CeMJVE+6cIbE3eHvK+CrtiWImtIFkPH5KfUiQpLFGDxhdVgvja1skx36SWD7TBBZsIiBMPRz46Z1mV90GahVUdJcA50i4K2AeA"
            + "hJbohWrhgyNaIYmJ+7YDX2+6i85K0j//yYGCeMGLxEk3+U+QoGokL+QkQDDrKmxYki901NJTFysjikrSaFHbpRXQPIL2VLM3/rUjSotBG7RVLh"
            + "+xIA6E6pr0w38pDQslugXkI/zjesBY9G9C2fl+5CsFx1gE+gqh2JvEX8UxhTHlrPdPb7ePFAjCdIThCrBA/Gr90Laa7mJRVWf8Q5Kj4z8ixs6/"
            + "RSTi49o89G7+krEWMO79d9NrkQ3hUbJnfS3M9PkSI++PVUWcW50oNFWPJm2T04Dci+CS8YVimehFscVfqz8KDeFeuj/2xXzuGQQfpK0IJ595d9"
            + "mQhWMSsiIhHgaXW2dk0fuSPkdTRSPI3bwyKPwIF66sk+xeMNDUg0kAEmlE9a6w68Rt5FHsWhz0aEXOAe7TQJzm6AyYgMcEUTcOA88RRvkdfK9P"
            + "2PckB8eG8NYilhg4XnVxGeVUkMo2EUc+fq4lB6Ou+7v+xzIyaCEhJcRAAG4AY4pxAStaHBAIRKqsFORTeYTXcRi9sQRJ+ovmNDHP5klBhTUKp7"
            + "VJv36cg3N9QzecIXrkUDSlImrvO/3zzUf0EqaHNoXNB6sRWjmoOZIcRLqK5GtCHCaIaVaZqLygDQ1EUfy1nDKOVRkJgZum8ZJ1eQo6sTi0buqe"
            + "C5JGD17LUKb042Tj1a21zx2sBscHVEWif1hkcAmBDnUjr/+2qE7xOmbAXcue7xq0KDATkBgFlBDQ4IN+hX8FarLKEF9o4Ht54uUQjm5flsCmx2"
            + "smoApP8JLlllcK07dOEVY2m2B8DkyApjHOxN6+re3jebo5tHmMOiWwAH3xhG5D4U/sTUzCDndexwRnqX9HlvAAe/cLWBmf6Xps4UMjQZXJmmkk"
            + "eZsXlfHi7RRjsQ1PgFtVgoTsEvqYpwDVExKjw7tBEFc4WmC8M9crcTg+xZ1ordQ2HLKm94Kl1dXT2xY6EsAfUc15EsBiSHIX4fE5v9DS3H1O/f"
            + "gsC6tkX8NULUdb0dagYpMTWjVRLHzBH5Ax3YqCjqhigA8Ta0kc1I+eLxGqfALzU4JCJ4hb7knl/r02918mGk3hH6mLTOqsMUh8ZpXWD28mD3TN"
            + "5JmwTedcYfrnCh/jfxhxgxog0e2Nx6hIepfZTs8UT7hOzFnVEmEKVYJyIabeOYAJJBdWi8hCsNnJxEhksZHbcGwRStZC69By3lLP+CjERlR/v9"
            + "LwIGETmGPk5OEVcKM2Rbs722LlyTkdoXvykWO1jqROVSk/5CSujCVKy1TokfNc2pdHyZNZL8dj86Wbtrk6JMDBwGVR6JJBFCK6hER7qspXNY1B"
            + "1a3/Y8JlfHxrFT3FuIOy7hXu4pAuXIhbYFyQisP/fax/iGuVdZxwd2nv28DSrtKzexOJegMC//U3EEVSqlm5sHhuoSOLgEKl7eQ4vgxUNqAPe+"
            + "8VCjEQ60rYbs23jt2I3XJiNOgNoLGDlGmhrs5PkS7xmv851UhV7+g+s8qJWoQH9TYkFz9g7UftQBwmXDmWShIZQithPzxtQK5DGBjKOKrQ19sM"
            + "JmWLig/1uIfdjVyV6UUsoxvLlEf9AUyXeNTyeF8iKtEJJcpVJE4+SCtjKNQbodcLHGcBdxJKnIn6wDrNnMdlnTVLgptfoixbwsOrBWrstQZH2A"
            + "5x6Vl9swWhwFP5xxmMmTEuW9Lu/fRBAAq2RiyUSbBYVJcQ2KCerxa+hQfce3xI6CgfC630Znbh+J8bfOsT+l2Vwc63Hpl4JBxBbNNMcez+N+I7"
            + "QZQjM7kslmQ6ly1Cl38dbae4GWSuaZUyrJGhUWCaz96rxBqHTDBxjmlhlgrAa0fGXWYJGcDETQL/cwAseM9QXvmO3ZVzV8M0V1USxoDNHwt0GZ"
            + "+PPGP+CwAxnsztlaBm8rIBOmUDKGtAckU8d8Q1VOl0EvUpAEd5AvfXp38dfCn7igIHETUFjait01T8Z2YHF2xVLkjXx9SPmBZS22MAP4hOJawl"
            + "WyyzFcJqR+wHsMjuvmPflhmaVRJzlw7c3j81YlTY1y0qd86DUsXOyGUJkmM/GJXQ65uqXFaDoH9HwTbTLEwcMYFLk0UfHJnF+lCGzoc+VqhsvP"
            + "2jdeE9MWuJhIIVqcMspsOaF+CriwNIFGs4phj05hKZ1wkFmZjUrIKp/PIvg0YTujDtFB0fI+TWDs+fueuWCNQV13JQHUGnDQ3qlAdyWHotpEAC"
            + "6H6kbo1mxW4KblPkjabI2rFIs+xs1QM1dB0Vr8bwvMvVKQa86IVkhcrgBXOvLSKTzv3k5v2lcZ7ORq5FRjuBhoNkmIcifjhsJmjn++EODy7kvB"
            + "xSoaJT0S38ZpNnLNC/ho8jeZ5LcDRLhb5/MDbvB7Et34WUtAuNKmvBZy3CRTculNGBcVqwCbtRRDecpS3xnWXkn5/uOwEIEDT9cbxxKMDz3C9+"
            + "H4iOF/C14Px0HgjI0oDjAmhw06zdef3tpzd0f9/oUEczIr+nrngP4fYWnvR8ZDNWMkTGRVsX4HkK+uAz7UFUp4OgS/av4lCxKE5OhCfxJGpSu+"
            + "+rI4HDVmCvsap8QkjRlgwao8IOv94uyHro1ZOCL/Gq2Wdfcmux4WNsVKg81P8AjpnKHkCob5Zv775hK8v2jy4mLKMv8F9SrxI3+wsXSA7aIG2T"
            + "zxmHzaF5/JMdqgVkzDW03CRBJL2q1HaI0ZNFqHGvDDdiecZGZAMIqNz7RLn8wmA0T23f9HcrPNwGM9Kb7Ur330YkW8Iy0ztIwBz6vQqrK6+uUI"
            + "ZuqTV8O5yJkD04wLTydrxHkhA+2XfdEY4phO+9fzbcBlXwYU5OCZXQcD1SNESclbRM0dpYaO397wT4xrc6PBUJ3ADs8e77HVueP0Mqi7NGrjL3"
            + "s8qzVIe9/ZD025t9OSkw89/UZAYKJc2UUrT2Hu0KmR30kScoFbITQ94b9EI8lraGKzUAEaBtYD2b7f2/NzPUVYB7JrZJKvEvcwYXypqUKHfD82"
            + "XIjU2w+/ULkXqEIEDIoXo5tYkbErlky7Eo4ajqE5966hhHTYAUkVHDFkJuiUnMVIkOFiCTHy6CsQsom9xKD7VOMgKMvrXnhv+r+ozSLPwjwDoP"
            + "ec6+3GfvDIspnxbSURP0b8p2bTlRguiN83D0HnmsT+2vCXm75jruKs00HftWR7qqbI2eQiZpvgDYsRad8qKygp7NT9mWpqbAOeZPp6h71kjXI4"
            + "MgbHtNnchIQU9X79dL64f0TWuxAbtEXjkGZyteEovBZOvLrh3eWrkvYSekrAFXr3/wY2UU5mvVByg6K1wJBivroMRaNQFgiizTW6Pjz4QztZFn"
            + "HdeiXZ/mpE5SLRofyvJ+DhNDo1TpinacBay68FZYbv7TNNjFL54lhHaqarFgcSStcvHQqRHhTISqX4+UU06Sc2Hg0RfcmV+xTAmjZSUb121HmA"
            + "zvX0xvfxfP10a0mqPX5TeFAlKoLGpGgZa9fpWCUE/YWWURxhnQBeO3EEKql3O2K3V/ruul7qQ5Eb4mRE7JWK5qfPl4bAnew7yAgv3oVPA/HbkA"
            + "dZ8Fxen8JZ66TVJ9obWAw7BsEgcGD6IZIrb26MxDu+6yUH95Rn/oMDR/ftt7JFyDRb74vPyINgauOtDq9Yw1ZGVxaBGixkVJd3uO06OMOE1z4e"
            + "GdZojvajnwLFcsnWODxKxTtEKD9XIc2rdd0eQqJlHyCg3Y+sI9GbDBhm1PCoRc86Zx7U3IyH1YrSvIpoInYZZTCQVh1Dw0UizJOK/ejRjn7Oim"
            + "tRKRKwxIgbMAJGGki/9kET87wnkYAfxqB3hdWHdFOH8iHk4pb3tacm01MMaO+VpBxLLqx+qZ7sgBXFCz2IF/OZrd/7FM8RKCwF1AZWQDU36Pa0"
            + "M6qle6nOhwI1P7/rBMRoUEgXkXI79D/VcH7Xh6ne3K1QoKeB4o6xHqNK5Buo4LHV/KWob7OX27szRmtSJklUY1dKIwj5HRT/BJ1nKP/ngVFNTL"
            + "g7fbDfSmLpSZKAzdpfDKn7ELg3Mf6k06JyXeLiDDypv1ITnb1M+nBi3PkBulwkzivnLXCT1/XijCC2DAV6O0h3fYnR9aabCNqDnLH0e4maOQVL"
            + "gtwl2tuPQ/KCbya1THJAYIpC+SH+RfcwaJ1bctsvBSEli+KM2ElG/wnCN6vQIJAfhjzFEPEJXsTWEk3GbfzQE9ZtPhtMUuR2Qq+WZm1taGCq0k"
            + "YIULa08u3m+MS5N7wmfIUHA1VtLhdyJoSO9SEglc/BUAdYaz6EYetiXHjyIyophA6nxGV0H0uI+F4Fqo5wKRMtZzrmNMLj84tULBCyObwqMjEA"
            + "Pf38GGyL/97IRI8VM6eWgtHsHNckeyOKhtCp5rshqjqVERJwpPHSv4W27PboJhx3NB+/w9HsFkoEfPgDXjP1GgiR2KDhCTg95lmXFKFvKhtUFx"
            + "G/lj+IBzTIPRVESbK9oZZHHb6Bd6AFTKS+jXvrddLH5laY9FrFt889E/8OeY/v4veXQoAw3CSVi/lVCth28UAjSHa4uQ7REUXJSCO3KGg4Fk59"
            + "KozuXUjxqQAVLgpF1Mqxll6IW2nYDPpeqC0SXVcUlnGI3edo88vvXguhgIscOYeoMyxUwJGBz8PuC8mnRjHQz0vEiDonRwHqoShWLKxLhzrn6l"
            + "wEv/0uh+yuv8g6pVfiKa2TsDScB0FY+cudio2kt/7LpayTPTRcCqJQ2AuX5sh+9IDIgndZWneioFgSuVxbRUIw18qfL4TeEf2U/Pg+1cDUAPtM"
            + "SUz9nPYqB8kFbvNRjwOoFaGeOS0FS6Sjdbc4XGTI+0fVNtqL9YNBbpH/7zkrYcsEVCgTArvpm0FqE/dhXwkj6ouoiHAQCbK2ru5al+GFUJxzVt"
            + "DCKTTBDlCDrxci5g0cshChAzCCXxB+vLZYVvnXRD5TbB1ZHYOV8F0LRWApX7IMj+/w4zzelHgcH5wSP47yzgftWLACfsUU8AUgBSAOVfvp7Xmt"
            + "lZaXbWplZ+zEpWa8euxMqqV1nUG8UhRWTJaVrlWa0bq/d9+6OjsqcODdVteUO9kEVo7lyje5efmvtqlyddUtWUrCnZ1M2QpEBjM9HDG7qpsUxb"
            + "ZXSjOMQ88ZDiYfl00cMyecamneEMra3qWIeM4qgOa16HRmZumR2HZzefw86LY5ySkuKQSmOcm/6McGiTIZm5i4xdma4sK10D44SzURweH2lcVU"
            + "7LaqqnpppJaTcaVumS0iYm8X0WF8V1oZguYhbtpo5avaneFE/Obmgvm5PNiI3VEW1oNa+pkbrXh+OPfOhoamTTFGnOYzaWL2fbldztJqbLWEvN"
            + "ZqvNlceKrOzfTXnKvFvERnOsl91St7A3p6zmm+TNkVvkN0dWdTJ5bBoyz5oSEYnGhlwi5LPfsUlT+vbruxuTVdHYFIaFqBNNLeUNUxFIICgUEI"
            + "pJB1UKOegDE8DAAYEAEQmROBWDSCzkQUWIyIiIiMyIJEmSDtDKCp2UXktZiBdHyAOJgp3M05QelWv26tJyYLs0WxFRO3hGqp5oPjdfkavTUJKf"
            + "LOrExSGpN9AofvL2sFoUB6WXJpftxCEuXiTuKEVf/aXUQ5lFwKabpa/KYDE213YGxb7PXLN65QLl8IK+xB5IrihfWxm8TLS4NqMuq6ecB/POaf"
            + "hFYaC0u4+N/m9HQSUAiZ8eBRPtULgh1BmkP1SoQfJ7KrlrMt4YiQUPyx0QGqjHJ6B5mPhfdocuUV1I5Wf8smgP8WgIkYzhq9yFcnk0TW/rbdLS"
            + "0Zg1sLEuXKJKPEUbgnSExko5H65rAQN2IXEG8HCC//1XkuI9v2bP1mCXu+wEGmmuVEE+RAf76dmGGRaeg1RUC++gdEfx5P2vEn5CDMCYbauf0i"
            + "KUif3lu2ChZjMkcgqShLGWeG/27ZGe+PSBEW3Nm1vAAgNEhm9ukKJ9yQ0PlxV70XK+U0QbM99ceMv2Hbn5yAUR/09bu1F6DwJZsdeVzQMYv44J"
            + "hs0KhRAmXIQ7KkGnnYPrBGCLQpFA20voetIAUmj3C8Vnm+7l3nmV/9+FNRCBj8p0TMk3/1HIeA7Zqu5d2u+tYv9232y6Kf2n8GB01tetN5jmmH"
            + "VS/B6ZsgpWet4qY+iRYNwFN5iwaCeFlrF68CrgEB+ayV4g4k0YQ2csBrzZJScErk2myj8iC93p5UihJhEkun1DrxGDiw6YSm4kc9BF9pfQ6JqB"
            + "xDZP6XfuTo54aOsK7vAqVNxDdwyOJH5Q3GYtwp+1XFLE04fAgztdaxz3mriCmjlSDnj5hO3MNfS4jIW/z3h5xkxWZDZxAaUPhO4FHpYJXo1yWo"
            + "ss+jPVOd3SLye3tROJLO9riqYjN2aWDVpMjP3K9rsBoIUWyhsQDBDAztrKCUVdGNExIUnATURPWvKsB0uwftQgFkRd+Zi1dRqeeDBO6Wr88pWm"
            + "ZaOP3zNmLU9IcPcegT9NZv7E+bNOttSevZBSV0FLNylJJC3tuSeHs3hn3y217kHT1bs8MA84SpqwlHmiDkZSsqmIpOMihDAdSfdejBHlXuyry9"
            + "QI9JVB1FMg9IEOqyzXjJFs05FyAZ97cHbuHq2ynULvE4NzOKSCEmleK2aJF+NuyaDGiAj2CNvmiYTOO+eCAuacwzHcev/qq+zQ8aqAonjJlF+q"
            + "fxh+byVHdgx9Fo0d1eeEqZ6KFqvX/MoNDCQT32iE6XXrF3EFrkdpZ3Xl9Kk6juSrg6atIVDV4zbix3LwP7E3+9/+ngs2pvG5/uuHizzjagh1uX"
            + "DBQ366dYyAq4tHbDXRu3rZ9jZLS0wZ9+07SUl1isBcV+//lyVFteNylB1IySI3cxxJvpdNVV8pisyZzdleZ1gEuzGKyzCKIQQIOxpqIyZoeJSs"
            + "yjPMnasp3pADSUHqEDgw/s3Ob+5+WKhmTysmVItjyMf7aU80bkx80PkIRYUOp9B9IZBxUjZHZU44nKRxVKBRJvRwUXWnn/IsIibZWIQH5k369b"
            + "Ys9QZXfczyf5CiVaq6zSdFbDtNcJCsWvROPkHNzRkQ46nTl3t1zDRAe4tdhzKnRd/mQgdkY0hxc/EtF1DmwiANLjjCD8pU9eS+SJo2Q2QMepY6"
            + "abaxqCUeQ0uuQHmLgD55JBcvKC9C+Ksh28BLgIrDgUFG1pvqhV8MTeuQ8uyMxVsmLBhY1ILi6w2vICMcVQz1f4bpSn4VQR2C97+swq0cOlxBpx"
            + "7Q4o9EegNrH0jOYKGLtSe7JeKc7OE9BWWpoBkmcNNu+YLnpyvlrMRX/hHWn1bg8hfyY3GgaimKap0Ds8SLtgpVxNpBHjEUSQJupg/YPFbIgw4x"
            + "X12P6Sh6yARmlhSk4DVuoyeLOX/DlgmjTlXw+IDyKitq7w/wIVUiVBh5p8W4nv0vA0AZ8Yd6niu+AIixaGOPc4jElgcbrNPPtnZ4yuMWaqnUh6"
            + "g8E0Aanp3bnfvQfZC0CfoUjrIW1wkmbw+XEdR83BFl4vZrbEg4oUM8dZMvQISoi/hIRTa1Vcpg0mKK7iAec7KA8JcSY3QB5ZU3Y3dVnnDoEh8c"
            + "yoDTISathShJ4ovhhmb9+68okojnvcGm+WcDbhtGPNblaYRTB4gfW2sn4sNqzb06YvW4RQaUOboqRTqA1ZK/oYFl2zTrJB+aVrt8nF2GvciwTA"
            + "rAnMJcaF0+J9ZcegADllhHrfWl45mahGbcOA9efrLmgOA60Z6XqBwzUfrpjCX3ZDo1AQlxGeOCuLF5n6EmsA/YPeIUJKTaqttjctNn4HFrtwA5"
            + "VwhR0U1JPlFM5h1aAVHoRI9LYEKeTWCFRJajYYkmHPyMvo+c35vXV57WbPUX2fnftYt7iSFe0RS4lBrWN6WxLeSLZyFuNb8DkF2QIF7MEtBa38"
            + "kfeIMhdYp8uBZ010meUZhKnW2t6sQgdGVFBcwLD2kCismr7L3vqoTFXAby0vWiLGiibj5mNH0kkHJg8vtsw0Xt8u+valXKQk0b6AbXYCUvAFxH"
            + "bjblPtr2p6duTcarC6IeZo2gx7tUMZHHgYi9L8o8S+NzU4HDMK70aTctZtDwUkWBD+JQwnzsBD3Ba8uIjfbGLiwoKf1kkC2n4cPKLR1Rzt0rON"
            + "1cwJrpy0bcXNb2IQVLPz5W2yMx+PacjIofkl75w4EzCY8LKBGo7UPHHMpoch5qAU0pI0MDxNrZKeWurX3Zk2WfaLz5lCZnXKBg1JftWYmrjRfs"
            + "okIU0YEX1KQt7RjfstKmxuqnMpSYP7O5TTcaT+K5L/ThMM3ODe+JRpDaay02JaRWY35fZML2gWG0qHtlPclgybbotrCJ+05/Yle7XH5DSvW4ZP"
            + "aMaU+CFt5HsIMj0nqWlL3ZLcEVAg8z6IbbmaxRySFW0oZKTlX5tRCV5UlFuYJPCwl3ZIuUn/349m/p2hYwnRxSMmBScOFM7fLEvJ+YS1kKqe8/"
            + "0c+ckguzBENZ+MRFQ5SUKAebKFUDp5/DBPCFsMxIGjgiyyVraxs21TuMWXmcK1iSkTL2t3w8cFZGoXRO/Tx/wO9/iE/2NIjhLDtzJQSmsGJte9"
            + "pPtDQX1wf0VHU6uZwKc6NsfrTjkDO8V/k0NqnvRwI75hFRrqU80/OdOr+KKk697II9Py5pWg/GEAckgkWnLdotFu+VC6JVXUP9D/5DxGlk9K3h"
            + "PdbS5fDB+Mq5VEMLSByJDGAmwCuAMLJuqwYQC21uEb/J/mRiFWuUro+jOssdIgmjdfFewVt8N60rwzaGOnNKKqWH0hE0WteQe1xvCv4r8vvr43"
            + "ZnZ1rg5bQO1WNWYkmYz1LT/yykYsoW4FCm4NhToj6pSueBi+ksSED7o4WrEf/M0U94ahezt1LkXw8Wj0BvgOJYpXKsBoARirT4LNLjdKV3ly48"
            + "QI589l5k+EWT/xqoOusWjlRj11uiIY6mBcn/1r8YwJKbUrX599JZwd5Dyu/ykeKtMjK5BEOPz/cAGNEqMWCQEh9rsD4ItQzdH+z0E/djo2qaTz"
            + "WBGcrKCDAnT8obsZ7FACkhf8hL+ZkHPFI62iVTJgPfBuP2IC0sABP4SaCrkSILCQP6UJwcryLM30VckXMNmkWALGmh13VHxh1S0DD8oWs4DU7Y"
            + "jwBXvv8QAhQ0ADh+DseDxptD0pEPjmwMFDlX+ftBEsIDi5qc0n9ToB9Ed/W8IK5m2CVXNmCf47ORxWbRnXugPv3cNCFqUWC/dQ9+he49f4k6BH"
            + "+Jl+zDmbFPpGq3UQGurBo0Sej6xSqGjKyKgxElxt2PHu6JcX1TcbquhjZ7YXHNUQyAGEpGCm3boAI7Im6nMJXsWgpjc1u9aP4QT0/LMHH7S7xZ"
            + "a4FOtjC66PRqG1wF9IBNEOf2juLgoydssYnVnUXaeccdgVdWWZYKvzrKJEHTs+njjWFAFzcvvz7QMY52xb7aRuM551pmUu1xQl3C+hFxQEm4TL"
            + "YRunN06DgM482mv4tL9CJsgRFN6pCNOn2tuXmY1z2d3L9xngFsqSBAT9hAjxK2NUPb9UN/xjKQWF27bff/Q2VmZgoiEUQv09Eja1orL3J6NC3n"
            + "Y53d4kSUnhXSklZEElRdomjtJWrFj6whWqY6SUIuJhQTgeSmcminI8o9nBZ1gJi+mAQReuOiZ9/1hOZ/HGlhtMpmmTBctipK0k+zWRyfsJesr0"
            + "If03X2tjuVNev807pGVAe8EvTw1O3e6df8SqKZupPb9sHNf1FBe2q3vA0jThDsYSBWKN7GXaYcIUAUGi45hEBdM5ULSQHoD3/ANbWqBbdB0Rlp"
            + "lTSPkrlcw8lnf3SNsq/Jn+YuxgW/BlNLkfF++JEsC5EWKfI2lZjdPGcfmbDwPnqiLq5PDhRWscgXYWGQ1f4rJ4ejPx3T/UBdtxLbDYMxowKBTV"
            + "+WiIOOGmT2e6hOqgJjxsU0xHIo2C6nadgKimO3urhJMcrpwy1QUZ2nqY62z5cPyokzPpb8ughN19zf85QqdILRiPXm9wh0KqntoL+0HaUQTTD1"
            + "X/7OjwmqGyUA2lkG37bXO31NOuUYT+Pg+RJ+usgNpyvY+g8m5n9W++9iVkpIhHPgN1I4rMa1LUnQKD2EUthY4FRqz/r2D9ka+RGReGb7TUaGHD"
            + "UsRWgSu32h/snJq5OlbFq5Gh67z2Y6tsFBs0SCvkMCbTbD0i/9ueFM1iBTSAuXHw9l6gAGJkaom7cqkA3+xJ7ilSjrQRjBl5slvZFsyBsIstfi"
            + "IcYBSkVabNZDlYvr/3VcEdn/ShvU9YpHzx3i/eLXM6SeMSkKKfy7VX4a9CPuoSjK6nkrfWw97xeDvVGiPp8Jo+g6s/mlNzUInOeE12ynxT7Mbf"
            + "BMavHZsySrSBkVyoe0ZTAkOMumwLCrpn0S2RnzFLeSBuGdSdFAUH0gE8IVWk5pdkOJcfZ4uHaTtXb+yCJg7qLuNRfA3WZr1sid/EjkMSr61gwu"
            + "V0ze8WsVX9UAIa+4fWkGpo/gUd5jxqkaknRaHc2CtPw8m/mw+F3qieOxwETdQin0qZMduqJVQ9KAkS+BuvWP/hSqAUBIaVj3FtTgGsv0BTKQT0"
            + "bofamiP/O0xSJPkGnWt/qMNznk2AUvB6efGNZhzQCGcxu5armNTE/5XpKc8R486/iT31WFhqZdxuBSaNf9Fg191+UJkRbKYLOayIQry6h+L8re"
            + "pERYDh9f7kC0YjCuELxSSn0pBYhd5ge7BzNG9uwdxsBDObSdn7Ll1BSjhIsNmjG844MKJ2nx+tPnWgTqRgrxJ4jLaMpdyBYjqW+cu/SXIUvwSm"
            + "SK71wHUAmhTkULMTdqLyZ6BeMAqSIytTUFbLGCDKkbHL00b0mFJlMhxawEwtiYu0eiScMOtOPstsVK82Yn58XMj5gKbOqT8kJyNAa2WpBrALrC"
            + "oVEkz4BpV3S6tquPfd9aQ8il15WNT4zdOr9NoQQDRH8XVmtmlXcHCVszVhkrVVoM2ortEw+Yq7ulomoqCVYpLKKoMRCS6/jD+b9O9YKIMmG0MS"
            + "7qygME0x4k",
        "noise": "KLUv/QRYLTEASmqAGDhArOwVCA1HBlG5YT+QamssHjQkKDpL8VH2DSFHiXzC/qOtwLch8hReGk5FN2lPfxP2fqI2Y1HdaV0BXwFuAbRb7um1pW"
            + "vlO4fJd8reYBrmsXgaZ1UdzNnMvT2pPvfE2H3ZhLs9vbliN8eCZzkNuqp9+dxKk7bPtF3ZbPZbtvtDWf6F7UmiLAyyeNEY5nl1VEfv2qG/y30u"
            + "nBp7XiudAZEzXjoL3rlfp7P4bq7ZX1R246G8EgaMOmU+X4ZbzdOj6/qW9ZqUVXXHnPP7xRtXXe+2RtvlVJrsbZvSh/RpOY6c9kG2VW9Dnmt3lc"
            + "WV3ZErOfeBOxjelHFC9bdSp8ofStMFidOYxSuJd4zUj3MvrKGxcdj/3OHzyNdovtdO1Is2M8c51yZUrn8789X1nv0rVpvy9XzjZbxtFQf3XQzd"
            + "b7saOVP5/MVaxrYoTvlz1Ry2/OFbX7Y2v6p3uq8Va63an477crX5b9VcrgvI1DmRTxsQ+LSX7U5vNotvLX3B++368LVuvWj2CHzd05nn4eaPXF"
            + "22W2v9VzBr5SKymmxFV83zZ0tlRqWrncsyzTr2jG3QWPP+zu7ZwZXGjbD6+mzEuem8abb57skeWGTVdM8l0dXD0S/NBkKLbOxCdbLv29sZT3Wu"
            + "NXyH9X5p8oUqYzAz6IP/4Q0GGocs4u3faP4NZ792FazfWdiVjat1ZSn/3A7PZiAs2lrRQnj606LHKZSl0f1zduU+2G81w35YXHvGx5rn6Wrbfc"
            + "TtauvPGf+2PLgic1Gpb8nKTYN/1W3vYxzektlOnazW6lMezMVySvf1BxvqblGNa8Tik8W+MxwOq4NJfMWvZL8XkqjzbfctlNFEJp23s5w0suhf"
            + "6mt3cK1zInEwne2pM3Xq7GYrrlPZ6pX8Y7X1J5TeQHzP6SJ+43IbTwbr4UN2J1X9Vk6rvCN918siNMeyib6UbVeeCe1zQhcu62jba0PeOlyqAp"
            + "H91Pj6dY4FynFr067orEpF4m5sKZQJ890s9nrlplNdWwEzFhcEmQpMcaEw5CgjRQ8VjT5FjCkEOosAQH1yoAYF1aIxRJ+QqyllKQH3nQLVByzJ"
            + "EVlkOKSiTtywMOAnaGrqTtTvyUWgCasPR2QMmDmyTSGMhmEzJ0yctqQ2os3V1eDcumaVtY/1Dt+BOl4Wc/VLnWzmC2HIY0yuc/5+5oR27JaTxv"
            + "zoey793TDn5krkjcdsIq9DwrhV5lmeptu3TzahtLH9q4q77eZ1luoChzf7fMX3838Va8nb9MX/284YfZm/zCXjRWV15mO9DvSFPHBX9UpGXWMc"
            + "/d/Zb8q417e9ulH2LdcasdYWaXmLxQ6fNKarh9qORf/Hh3TspsNiRSZ7G3fDaDwzV70W1hLK4nid8fKqlVGP1a3dsn69uLRbwJ4vqnQJ1733a9"
            + "6zqsaKMFO2RpPQ16r46v2aXmzWoP4dnLUxpLJ/Vz++WWz6eH2Om8wiLevp870aW1gO/pyris+yZxSoPqcsvHTp9YwXTAZU9DWuPB1+Xbr4afc8"
            + "o9BYgMohqblDWJJTUImJdMgnGgINSkAixkjYMPXm9eTFnyeSCmiNCBTarIASVeBJaamBfnNCBgWIJSPedJHxakLUSFLaJErSK0I0icGQSDfRUJ"
            + "gdRVgLKpjpxFeKg9RwFAQKx3CmxFCIBAhShDQ6UannM6vk8jnAQUvrBqVkzY9BVE2X3qATT9x8nmt0AoXCzLFBY8CWTlKc1gw04jBTCsmQilpB"
            + "bJk09P0okYGJ/mBqCoXLDaYgaHB4klObI9Xi7DSAOklCbTwCFR5FGUBYU4hwMVLJDtTihnOEA7SHjkA79sDYVMeD7Cfxe2EwpVYG2LRCooTJBQ"
            + "OcQmiSvyRwoWiKEKRyCZqjjwUkmDYJlHEEwPHDF/nBDTY08IOjyhRI7B06Q0zIg977A5QiE8xcKvMCE3sUTJqI45k2AkdSsmJMGEu3AzIFWgEw"
            + "MCxYWDp0tGOlNzRwYxPIyZUjfShJiYF9zGgRBAHUB98oSo4dVRMOh5SWAqz4EEL3emHOmLHS6ThVwVDgvISMBaLYtPZUEWkFI7Q4yI2wKWKU5o"
            + "+ay/SlDfUVQnic9JoCACDdeu8=",
        "run": "KLUv/QRYVAAAEHh4AQD7/znAAk0AABB4CgEA3IIHQuk3ev4=",
        "nocheck": "KLUv/QBYNQgA0g4sIFCHtg2GypBIs1Gb35r+/v9EDEQVegF6qn68wUdVJcIahPfwWCgUiUUirSV4iIzD0UPEQx7Py3IKUmgstRjrtoF8o9uajx"
            + "4iI+kGrIIociwFkOe1CxNo57Rjf9IdvXeFlUnQGVWIShJWWHbZ2U3Pt03KgDXn6Mwm1jyfllr+5BdpjvHRGdb+5BHbUOZtDL20WTEr4uFsM+G9"
            + "J6+taRvVR5gvWD56N202rOb6+XUO+k8hIKAiGTXyARXjkFvSEJwAwQvEZsScTpJixymqKFCdwQ7iwHMW3+8EIjDK6bWxvFDqQpKDqAy7ETBx5z"
            + "NLVWW78MAEIR64+3VeF2VYCV2KxPY9AQ==",
    ]
    static let bigLength = 156846
    static let bigLines = 760

    static func frame(_ name: String) -> [UInt8] { [UInt8](Data(base64Encoded: frames[name]!)!) }
}

@Suite struct ZstdDecoding {
    @Test func checkEventFramesDecodeToTheirText() {
        for (name, text) in DeepSeekFixtureText.all {
            let frame = ZstdFixtures.frame(name)
            #expect(Zstd.frameEnds(frame) == [frame.count], "\(name)")
            #expect(String(decoding: Zstd.decompress(frame), as: UTF8.self) == text, "\(name)")
        }
        #expect(String(decoding: Zstd.decompress(ZstdFixtures.frame("nocheck")), as: UTF8.self) == DeepSeekFixtureText.task1)
    }

    @Test func multiBlockFramesDecode() {
        let big = Zstd.decompress(ZstdFixtures.frame("big3"))
        #expect(big.count == ZstdFixtures.bigLength)
        #expect(big.filter { $0 == 10 }.count == ZstdFixtures.bigLines)
        let run = Zstd.decompress(ZstdFixtures.frame("run"))
        #expect(run.count == 140_001 && run.dropLast().allSatisfy { $0 == UInt8(ascii: "x") })
        #expect(Zstd.decompress(ZstdFixtures.frame("noise")).count == 1700)
    }

    @Test func damagedOrPartialFramesStopTheRead() {
        var frame = ZstdFixtures.frame("big3")
        frame[frame.count / 2] ^= 0x40
        #expect(Zstd.decompress(frame).isEmpty, "a damaged frame fails its checksum or its decoding")
        let two = ZstdFixtures.frame("task1") + ZstdFixtures.frame("task2")
        let partial = two + ZstdFixtures.frame("task1").prefix(12)
        #expect(String(decoding: Zstd.decompress(partial), as: UTF8.self) == DeepSeekFixtureText.task1 + DeepSeekFixtureText.task2)
        let skippable: [UInt8] = [0x50, 0x2A, 0x4D, 0x18, 3, 0, 0, 0, 1, 2, 3]
        #expect(String(decoding: Zstd.decompress(skippable + ZstdFixtures.frame("task2")), as: UTF8.self) == DeepSeekFixtureText.task2)
        #expect(Zstd.frameEnds(skippable + ZstdFixtures.frame("task2")) == [11, 11 + ZstdFixtures.frame("task2").count])
    }

    @Test func xxh64KnownValues() {
        #expect(XXH64.hash([]) == 0xEF46_DB37_51D8_E999)
        #expect(XXH64.hash(Array("abc".utf8)) == 0x44BC_2CF5_AD77_0999)
    }

    /// Round trip through the zstd command line at several levels, when this Mac has it (Homebrew zstd).
    @Test func roundTripThroughTheZstdTool() throws {
        let tool = "/opt/homebrew/bin/zstd"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return }
        var text = ""
        var seed: UInt32 = 12345
        func next() -> UInt32 { seed = seed &* 1_103_515_245 &+ 12345; return (seed >> 8) & 0xFFFF }
        let words = ["read", "file", "turn", "step", "tool", "zstd", "frame", "assistant", "message", "usage"]
        for i in 0..<5000 {
            text += "{\"type\":\"\(words[Int(next()) % words.count])\",\"seq\":\(i),\"time\":\(1_795_000_000_000 + Int(next()) * 7),"
                + "\"data\":{\"n\":\(next() % 900),\"w\":\"\((0..<Int(next() % 12)).map { _ in words[Int(next()) % words.count] }.joined(separator: " "))\"}}\n"
        }
        let input = Array(text.utf8)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenOverlay-zstd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appendingPathComponent("log.jsonl")
        try Data(input).write(to: plain)
        for level in ["-1", "-3", "-9", "-19", "--fast=4", "--ultra -22"] {
            let packed = folder.appendingPathComponent("log\(level).zst")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = ["-q", "-f", "--check"] + level.split(separator: " ").map(String.init) + [plain.path, "-o", packed.path]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            let frame = [UInt8](try Data(contentsOf: packed))
            #expect(Zstd.decompress(frame) == input, "level \(level)")
        }
    }
}

