"""Request bodies and shared enums (section 4). Validation errors carry the codes of section 2.1."""

from __future__ import annotations

import re
from datetime import datetime
from typing import Literal, Optional

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator
from pydantic_core import PydanticCustomError

FlatSize = Literal["under_50", "50_to_80", "80_to_110", "over_110"]
HotWater = Literal["central_boiler", "electric_instant", "electric_tank", "not_sure"]
ShowerDuration = Literal["under_5", "5_to_10", "over_10"]
Heating = Literal["gas_central", "district", "electric_heaters", "heat_pump"]
Appliance = Literal["washer", "dishwasher", "dryer", "oven", "gaming_pc", "e_scooter", "fan_heater", "freezer"]
DayPart = Literal["morning", "midday", "afternoon", "evening", "night"]
DayType = Literal["weekdays", "weekend"]
Focus = Literal["cutting_co2", "saving_money", "with_my_wg", "seeing_progress"]
NudgeFrequency = Literal["weekly", "few_times_a_week", "daily"]

EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


def _err(code: str, message: str) -> PydanticCustomError:
    return PydanticCustomError(code, message)


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class RegisterIn(Strict):
    name: str
    email: str
    password: str
    invite_code: Optional[str] = None
    accepts_terms: bool
    terms_version: str = "2026-11"

    @field_validator("name")
    @classmethod
    def _name(cls, v: str) -> str:
        v = v.strip()
        if not 1 <= len(v) <= 50:
            raise _err("name_invalid", "Name must have 1-50 characters.")
        return v

    @field_validator("email")
    @classmethod
    def _email(cls, v: str) -> str:
        v = v.strip().lower()
        if not EMAIL_RE.match(v):
            raise _err("email_invalid", "Enter a valid email address.")
        return v

    @field_validator("password")
    @classmethod
    def _password(cls, v: str) -> str:
        if len(v) < 8:
            raise _err("password_too_short", "Password must have at least 8 characters.")
        return v

    @field_validator("invite_code")
    @classmethod
    def _invite(cls, v: Optional[str]) -> Optional[str]:
        v = (v or "").strip().upper()
        return v or None

    @field_validator("accepts_terms")
    @classmethod
    def _terms(cls, v: bool) -> bool:
        if v is not True:
            raise _err("terms_not_accepted", "You must accept the terms.")
        return v


class LoginIn(Strict):
    email: str
    password: str


class RefreshIn(Strict):
    refresh_token: str


class SettingsIn(Strict):
    share_progress_with_wg: Optional[bool] = None
    improve_recommendations: Optional[bool] = None
    reminders: Optional[bool] = None


class HomeSlot(Strict):
    part: DayPart
    days: DayType


class ProfileIn(Strict):
    household_size: int
    flat_size: FlatSize
    postcode: Optional[str] = None
    yearly_kwh: Optional[float] = None
    hot_water: HotWater
    shower_duration: ShowerDuration
    heating: Heating
    appliances: list[Appliance] = Field(default_factory=list)
    laundry_loads_per_week: Optional[int] = None
    dishwasher_runs_per_week: Optional[int] = None
    home_slots: Optional[list[HomeSlot]] = None
    washer_has_delay_timer: bool = False
    focus_areas: list[Focus] = Field(default_factory=list)
    nudge_frequency: NudgeFrequency
    shares_check_ins_anonymously: bool = False

    @field_validator("household_size")
    @classmethod
    def _household(cls, v: int) -> int:
        if not 1 <= v <= 6:
            raise _err("household_size_out_of_range", "Household size must be 1-6.")
        return v

    @field_validator("laundry_loads_per_week", "dishwasher_runs_per_week")
    @classmethod
    def _runs(cls, v: Optional[int]) -> Optional[int]:
        if v is not None and not 0 <= v <= 14:
            raise _err("runs_out_of_range", "Runs per week must be 0-14.")
        return v

    @field_validator("postcode")
    @classmethod
    def _postcode(cls, v: Optional[str]) -> Optional[str]:
        v = (v or "").strip()
        if v and not re.fullmatch(r"\d{5}", v):
            raise _err("postcode_invalid", "Postcode must have 5 digits.")
        return v or None

    @field_validator("yearly_kwh")
    @classmethod
    def _kwh(cls, v: Optional[float]) -> Optional[float]:
        if v is not None and v <= 0:
            raise _err("yearly_kwh_invalid", "Yearly kWh must be greater than 0.")
        return v


class CheckInIn(Strict):
    occurred_at: Optional[datetime] = None

    @model_validator(mode="after")
    def _tz(self):
        if self.occurred_at is not None and self.occurred_at.tzinfo is None:
            raise _err("occurred_at_needs_offset", "occurred_at must include a UTC offset.")
        return self


class QuickWinIn(Strict):
    done: bool


class WGCreateIn(Strict):
    name: str

    @field_validator("name")
    @classmethod
    def _name(cls, v: str) -> str:
        v = v.strip()
        if not 1 <= len(v) <= 50:
            raise _err("name_invalid", "WG name must have 1-50 characters.")
        return v


class WGJoinIn(Strict):
    invite_code: str


class AgreementRule(Strict):
    text: str = Field(min_length=1, max_length=200)
    habit_code: Optional[str] = None


class AgreementIn(Strict):
    rules: list[AgreementRule] = Field(max_length=10)
