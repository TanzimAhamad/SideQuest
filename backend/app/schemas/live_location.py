from datetime import datetime
from pydantic import BaseModel, ConfigDict, Field, model_validator


class ReverseGeocodeResponse(BaseModel):
    latitude: float
    longitude: float
    place_name: str
    city: str | None = None
    country: str | None = None


class LiveLocationShareRequest(BaseModel):
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    sidequest_id: int | None = Field(default=None, gt=0)
    group_id: int | None = Field(default=None, gt=0)
    conversation_id: int | None = Field(default=None, gt=0)
    recipient_user_id: int | None = Field(default=None, gt=0)
    duration_minutes: int = Field(default=60, ge=5, le=480)

    @model_validator(mode="after")
    def validate_target(self):
        explicit_targets = sum(
            target is not None
            for target in (
                self.group_id,
                self.conversation_id,
                self.recipient_user_id,
            )
        )
        if explicit_targets > 1:
            raise ValueError(
                "Provide only one of group_id, conversation_id, or recipient_user_id"
            )
        if explicit_targets == 0 and self.sidequest_id is None:
            raise ValueError(
                "Provide sidequest_id, group_id, conversation_id, or recipient_user_id"
            )
        return self


class LiveLocationStopRequest(BaseModel):
    sidequest_id: int | None = Field(default=None, gt=0)
    group_id: int | None = Field(default=None, gt=0)
    conversation_id: int | None = Field(default=None, gt=0)
    recipient_user_id: int | None = Field(default=None, gt=0)

    @model_validator(mode="after")
    def validate_target(self):
        explicit_targets = sum(
            target is not None
            for target in (
                self.group_id,
                self.conversation_id,
                self.recipient_user_id,
            )
        )
        if explicit_targets > 1:
            raise ValueError(
                "Provide only one of group_id, conversation_id, or recipient_user_id"
            )
        if explicit_targets == 0 and self.sidequest_id is None:
            raise ValueError(
                "Provide sidequest_id, group_id, conversation_id, or recipient_user_id"
            )
        return self


class LiveLocationResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    user_id: int
    username: str
    sidequest_id: int | None = None
    target_type: str
    target_id: int
    latitude: float
    longitude: float
    place_name: str
    is_active: bool
    expires_at: datetime
    updated_at: datetime