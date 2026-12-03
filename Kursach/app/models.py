from datetime import date, datetime
from decimal import Decimal
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class InputModel(BaseModel):
    model_config = ConfigDict(extra="forbid")


class CustomerCreate(InputModel):
    first_name: Annotated[str, Field(min_length=1, max_length=80)]
    last_name: Annotated[str, Field(min_length=1, max_length=80)]
    email: Annotated[str, Field(min_length=3, max_length=254)]
    phone: Annotated[str, Field(min_length=3, max_length=32)]
    status: Literal["active", "blocked", "vip"] = "active"
    birth_date: date | None = None
    marketing_consent: bool = False

    @field_validator("first_name", "last_name", "phone")
    @classmethod
    def strip_required_text(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("value cannot be blank")
        return value

    @field_validator("email")
    @classmethod
    def normalize_email(cls, value: str) -> str:
        value = value.strip().lower()
        if "@" not in value or value.startswith("@") or value.endswith("@"):
            raise ValueError("email must contain a valid local and domain part")
        return value


class CustomerUpdate(InputModel):
    first_name: Annotated[str, Field(min_length=1, max_length=80)] | None = None
    last_name: Annotated[str, Field(min_length=1, max_length=80)] | None = None
    email: Annotated[str, Field(min_length=3, max_length=254)] | None = None
    phone: Annotated[str, Field(min_length=3, max_length=32)] | None = None
    status: Literal["active", "blocked", "vip"] | None = None


class AddressCreate(InputModel):
    label: Annotated[str, Field(min_length=1, max_length=60)]
    recipient_name: Annotated[str, Field(min_length=1, max_length=160)]
    country_code: Annotated[str, Field(pattern=r"^[A-Z]{2}$")] = "RU"
    city: Annotated[str, Field(min_length=1, max_length=100)]
    street: Annotated[str, Field(min_length=1, max_length=160)]
    postal_code: Annotated[str, Field(min_length=1, max_length=20)]
    address_line2: Annotated[str, Field(max_length=160)] | None = None
    is_default: bool = False


class CategoryCreate(InputModel):
    category_name: Annotated[str, Field(min_length=1, max_length=100)]
    parent_category_id: int | None = None
    description: str | None = None


class CategoryUpdate(InputModel):
    category_name: Annotated[str, Field(min_length=1, max_length=100)] | None = None
    parent_category_id: int | None = None
    description: str | None = None


class ProductCreate(InputModel):
    sku: Annotated[str, Field(min_length=2, max_length=48)]
    product_name: Annotated[str, Field(min_length=1, max_length=180)]
    category_id: int = Field(gt=0)
    price: Decimal = Field(gt=0)
    discount_percent: Decimal = Field(ge=0, le=100, default=Decimal("0"))
    is_active: bool = True
    initial_quantity: int = Field(ge=0, default=0)
    reorder_point: int = Field(ge=0, default=0)
    weight_kg: Decimal = Field(gt=0, default=Decimal("0.100"))

    @field_validator("sku")
    @classmethod
    def normalize_sku(cls, value: str) -> str:
        return value.strip().upper()


class ProductUpdate(InputModel):
    product_name: Annotated[str, Field(min_length=1, max_length=180)] | None = None
    category_id: int | None = Field(default=None, gt=0)
    price: Decimal | None = Field(default=None, gt=0)
    discount_percent: Decimal | None = Field(default=None, ge=0, le=100)
    is_active: bool | None = None
    weight_kg: Decimal | None = Field(default=None, gt=0)


class OrderItemInput(InputModel):
    product_id: int = Field(gt=0)
    quantity: int = Field(gt=0)


class OrderCreate(InputModel):
    customer_id: int = Field(gt=0)
    address_id: int = Field(gt=0)
    items: Annotated[list[OrderItemInput], Field(min_length=1, max_length=100)]
    external_reference: Annotated[str, Field(max_length=100)] | None = None
    delivery_instructions: Annotated[str, Field(max_length=500)] | None = None

    @model_validator(mode="after")
    def unique_products(self) -> "OrderCreate":
        ids = [item.product_id for item in self.items]
        if len(ids) != len(set(ids)):
            raise ValueError("each product may appear only once; combine duplicate quantities")
        return self


class PaymentCreate(InputModel):
    provider: Annotated[str, Field(min_length=2, max_length=40)]
    provider_reference: Annotated[str, Field(min_length=2, max_length=120)]


class ShipmentCreate(InputModel):
    carrier: Annotated[str, Field(min_length=2, max_length=80)]
    tracking_number: Annotated[str, Field(min_length=2, max_length=120)]


class Pagination(BaseModel):
    limit: int = Field(default=50, ge=1, le=200)
    offset: int = Field(default=0, ge=0)


class OrderFilters(BaseModel):
    status: Literal["created", "paid", "shipped", "delivered", "cancelled"] | None = None
    customer_id: int | None = Field(default=None, gt=0)
    from_date: datetime | None = None
    to_date: datetime | None = None
    sort_by: Literal["order_date", "total_amount", "status", "order_id"] = "order_date"
    sort_order: Literal["asc", "desc"] = "desc"
    limit: int = Field(default=50, ge=1, le=200)
    offset: int = Field(default=0, ge=0)

    @model_validator(mode="after")
    def validate_date_range(self) -> "OrderFilters":
        if self.from_date and self.to_date and self.from_date > self.to_date:
            raise ValueError("from_date must not be later than to_date")
        return self
