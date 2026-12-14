package com.example.flaggate

import org.springframework.web.bind.annotation.PatchMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RestController

data class ToggleRequest(val enabled: Boolean, val reason: String)

data class ToggleResponse(val key: String, val enabled: Boolean)

@RestController
@RequestMapping("/api/v4/flag-gates")
class FlagGateController {
    @PatchMapping("/{key}/zeta-toggle")
    fun toggle(@PathVariable key: String, @RequestBody request: ToggleRequest): ToggleResponse =
        ToggleResponse(key, request.enabled)
}
