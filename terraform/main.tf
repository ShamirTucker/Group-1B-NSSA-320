
terraform {
  required_version = ">= 1.9.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.14"
    }
  }
}

provider "azurerm" {
  features {}
}

data "azurerm_resource_group" "project" {
  name = var.resource_group_name
}

resource "azurerm_virtual_network" "project" {
  name                = var.vnet_name
  address_space       = var.address_space
  location            = var.location
  resource_group_name = data.azurerm_resource_group.project.name
  tags                = var.tags
}

resource "azurerm_subnet" "project" {
  name                 = var.subnet_name
  resource_group_name  = data.azurerm_resource_group.project.name
  virtual_network_name = azurerm_virtual_network.project.name
  address_prefixes     = var.subnet_prefixes
}

locals {
  vms = {
    hades = {
      hostname   = "hades"
      private_ip = "192.168.100.10"
      purpose    = "Ansible control node"
      public_ip  = true
    }
    thanatos = {
      hostname   = "thanatos"
      private_ip = "192.168.100.11"
      purpose    = "WordPress webserver"
      public_ip  = true
    }
    hypnos = {
      hostname   = "hypnos"
      private_ip = "192.168.100.12"
      purpose    = "MariaDB database server"
      public_ip  = false
    }
  }

  nsg_rules = {
    hades = [
      {
        name                       = "Allow-SSH-From-Admin"
        access                     = "Allow"
        priority                   = 100
        protocol                   = "Tcp"
        destination_port_range     = "22"
        source_address_prefix      = var.admin_source_cidr
        destination_address_prefix = "*"
      },
      {
        name                       = "Deny-SSH-From-Virtual-Network"
        access                     = "Deny"
        priority                   = 200
        protocol                   = "Tcp"
        destination_port_range     = "22"
        source_address_prefix      = "VirtualNetwork"
        destination_address_prefix = "*"
      }
    ]

    thanatos = [
      {
        name                       = "Allow-HTTP"
        access                     = "Allow"
        priority                   = 100
        protocol                   = "Tcp"
        destination_port_range     = "80"
        source_address_prefix      = "*"
        destination_address_prefix = "*"
      },
      {
        name                       = "Allow-HTTPS"
        access                     = "Allow"
        priority                   = 110
        protocol                   = "Tcp"
        destination_port_range     = "443"
        source_address_prefix      = "*"
        destination_address_prefix = "*"
      },
      {
        name                       = "Allow-SSH-From-Ansible"
        access                     = "Allow"
        priority                   = 120
        protocol                   = "Tcp"
        destination_port_range     = "22"
        source_address_prefix      = "192.168.100.10/32"
        destination_address_prefix = "*"
      },
      {
        name                       = "Deny-SSH-From-Virtual-Network"
        access                     = "Deny"
        priority                   = 130
        protocol                   = "Tcp"
        destination_port_range     = "22"
        source_address_prefix      = "VirtualNetwork"
        destination_address_prefix = "*"
      }
    ]

    hypnos = [
      {
        name                       = "Allow-MariaDB-From-WordPress"
        access                     = "Allow"
        priority                   = 100
        protocol                   = "Tcp"
        destination_port_range     = "3306"
        source_address_prefix      = "192.168.100.11/32"
        destination_address_prefix = "*"
      },
      {
        name                       = "Allow-SSH-From-Ansible"
        access                     = "Allow"
        priority                   = 110
        protocol                   = "Tcp"
        destination_port_range     = "22"
        source_address_prefix      = "192.168.100.10/32"
        destination_address_prefix = "*"
      },
      {
        name                       = "Deny-MariaDB-From-Other-VNet-Hosts"
        access                     = "Deny"
        priority                   = 120
        protocol                   = "Tcp"
        destination_port_range     = "3306"
        source_address_prefix      = "VirtualNetwork"
        destination_address_prefix = "*"
      },
      {
        name                       = "Deny-SSH-From-Virtual-Network"
        access                     = "Deny"
        priority                   = 130
        protocol                   = "Tcp"
        destination_port_range     = "22"
        source_address_prefix      = "VirtualNetwork"
        destination_address_prefix = "*"
      }
    ]
  }

  ssh_public_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

resource "azurerm_public_ip" "vm" {
  for_each = {
    for name, vm in local.vms : name => vm if vm.public_ip
  }

  name                = "pip-${each.key}-nssa320"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.project.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_network_security_group" "vm" {
  for_each = local.vms

  name                = "nsg-${each.key}-nssa320"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.project.name
  tags                = var.tags

  dynamic "security_rule" {
    for_each = local.nsg_rules[each.key]

    content {
      name                       = security_rule.value.name
      priority                   = security_rule.value.priority
      direction                  = "Inbound"
      access                     = security_rule.value.access
      protocol                   = security_rule.value.protocol
      source_port_range          = "*"
      destination_port_range     = security_rule.value.destination_port_range
      source_address_prefix      = security_rule.value.source_address_prefix
      destination_address_prefix = security_rule.value.destination_address_prefix
    }
  }
}

resource "azurerm_network_interface" "vm" {
  for_each = local.vms

  name                = "nic-${each.key}-nssa320"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.project.name
  tags                = var.tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.project.id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value.private_ip
    public_ip_address_id          = each.value.public_ip ? azurerm_public_ip.vm[each.key].id : null
  }
}

resource "azurerm_network_interface_security_group_association" "vm" {
  for_each = local.vms

  network_interface_id      = azurerm_network_interface.vm[each.key].id
  network_security_group_id = azurerm_network_security_group.vm[each.key].id
}

resource "azurerm_marketplace_agreement" "rocky_linux_9" {
  publisher = "resf"
  offer     = "rockylinux-x86_64"
  plan      = "9-base"
}

resource "azurerm_linux_virtual_machine" "vm" {
  for_each = local.vms

  name                = each.value.hostname
  computer_name       = each.value.hostname
  resource_group_name = data.azurerm_resource_group.project.name
  location            = var.location
  size                = var.vm_size
  admin_username      = var.admin_username

  network_interface_ids = [
    azurerm_network_interface.vm[each.key].id
  ]

  disable_password_authentication = true

  admin_ssh_key {
    username   = var.admin_username
    public_key = local.ssh_public_key
  }

  source_image_reference {
    publisher = "resf"
    offer     = "rockylinux-x86_64"
    sku       = "9-base"
    version   = "latest"
  }

  plan {
    name      = "9-base"
    publisher = "resf"
    product   = "rockylinux-x86_64"
  }

  os_disk {
    name                 = "osdisk-${each.key}-nssa320"
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  boot_diagnostics {}

  tags = merge(var.tags, {
    hostname = each.value.hostname
    purpose  = each.value.purpose
  })

  depends_on = [
    azurerm_marketplace_agreement.rocky_linux_9
  ]
}
